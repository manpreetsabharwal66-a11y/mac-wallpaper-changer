import AppKit
import Combine
import CoreGraphics
import Foundation

enum ScreenIdentifier {
    static func key(for screen: NSScreen) -> String {
        guard let screenNumber = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            let frame = screen.frame
            return "fallback-\(Int(frame.origin.x))-\(Int(frame.origin.y))-\(Int(frame.width))x\(Int(frame.height))"
        }

        let displayID = CGDirectDisplayID(screenNumber.uint32Value)
        let vendor = CGDisplayVendorNumber(displayID)
        let model = CGDisplayModelNumber(displayID)
        let serial = CGDisplaySerialNumber(displayID)

        if serial != 0 {
            return "display-\(vendor)-\(model)-\(serial)"
        }
        if vendor != 0 || model != 0 {
            return "display-\(vendor)-\(model)-id-\(displayID)"
        }
        return "screen-\(displayID)"
    }

    static func orderedScreens() -> [NSScreen] {
        let screens = NSScreen.screens
        let mainKey = NSScreen.main.map { key(for: $0) }
        return screens.sorted { lhs, rhs in
            let lhsKey = key(for: lhs)
            let rhsKey = key(for: rhs)
            if lhsKey == mainKey && rhsKey != mainKey { return true }
            if rhsKey == mainKey && lhsKey != mainKey { return false }
            return lhsKey < rhsKey
        }
    }
}

@MainActor
final class WallpaperEngine: ObservableObject {
    @Published private(set) var favoritesFallbackNotice: String?
    @Published private(set) var lastErrorMessage: String?
    @Published private(set) var lastAppliedDate: Date?

    private let settingsStore: SettingsStore
    private let library: WallpaperLibrary

    private var cancellables = Set<AnyCancellable>()
    private var workspaceObservers: [NSObjectProtocol] = []
    private var defaultCenterObservers: [NSObjectProtocol] = []

    private var schedulerTimer: Timer?
    private var wakeWorkItem: DispatchWorkItem?
    private var screenChangeWorkItem: DispatchWorkItem?
    private var spaceChangeWorkItem: DispatchWorkItem?
    private var didRunStartupScheduleCheck = false

    init(settingsStore: SettingsStore, library: WallpaperLibrary) {
        self.settingsStore = settingsStore
        self.library = library

        observeSettingsAndLibrary()
        observeSystemEvents()

        updateFavoritesFallbackNotice()
        reapplyCurrentWallpapers(force: false)
        syncSchedulerTimer()
    }

    var primaryActiveWallpaperPath: String? {
        if let pinned = settingsStore.settings.pinnedWallpaperPath,
           FileManager.default.fileExists(atPath: pinned) {
            return pinned
        }
        if let mainScreen = NSScreen.main ?? NSScreen.screens.first {
            let mainKey = ScreenIdentifier.key(for: mainScreen)
            if let path = settingsStore.settings.activeWallpaperPathsByScreen[mainKey] {
                return path
            }
        }
        return settingsStore.settings.activeWallpaperPathsByScreen.values.first
    }

    var currentWallpaperPaths: Set<String> {
        var result = Set<String>()
        if let pinned = settingsStore.settings.pinnedWallpaperPath {
            result.insert(pinned)
        }
        for screen in NSScreen.screens {
            let key = ScreenIdentifier.key(for: screen)
            if let path = settingsStore.settings.activeWallpaperPathsByScreen[key] {
                result.insert(path)
            }
        }
        return result
    }

    func isCurrentWallpaper(_ path: String) -> Bool {
        currentWallpaperPaths.contains(path)
    }

    func isPinnedWallpaper(_ path: String) -> Bool {
        settingsStore.settings.pinnedWallpaperPath == path
    }

    func keepWallpaper(_ item: WallpaperItem) {
        guard FileManager.default.fileExists(atPath: item.path) else {
            lastErrorMessage = "Could not find \(item.fileName) on disk."
            return
        }

        let screens = ScreenIdentifier.orderedScreens()
        var mapping: [String: String] = [:]
        var appliedAny = false

        for screen in screens {
            let key = ScreenIdentifier.key(for: screen)
            if applyWallpaper(url: item.url, to: screen, force: true) {
                appliedAny = true
            }
            mapping[key] = item.path
        }

        if appliedAny || screens.isEmpty {
            settingsStore.pinWallpaper(item.path)
            settingsStore.setActiveWallpapers(mapping)
            lastAppliedDate = Date()
            lastErrorMessage = nil
        }

        stopSchedulerTimer()
    }

    func setWallpaperFromDoubleClick(_ item: WallpaperItem, preferredScreen: NSScreen?) {
        guard FileManager.default.fileExists(atPath: item.path) else {
            lastErrorMessage = "Could not find \(item.fileName) on disk."
            return
        }

        let settings = settingsStore.settings
        let now = Date()
        var updatedMapping: [String: String]
        var appliedAny = false

        if settings.differentPerScreen {
            guard let targetScreen = preferredScreen
                ?? NSApp.keyWindow?.screen
                ?? NSApp.mainWindow?.screen
                ?? NSScreen.main
                ?? NSScreen.screens.first else {
                return
            }

            updatedMapping = settings.activeWallpaperPathsByScreen
            let targetKey = ScreenIdentifier.key(for: targetScreen)
            if applyWallpaper(url: item.url, to: targetScreen, force: true) {
                appliedAny = true
            }
            updatedMapping[targetKey] = item.path
        } else {
            let screens = ScreenIdentifier.orderedScreens()
            guard !screens.isEmpty else { return }

            updatedMapping = [:]
            for screen in screens {
                let key = ScreenIdentifier.key(for: screen)
                if applyWallpaper(url: item.url, to: screen, force: true) {
                    appliedAny = true
                }
                updatedMapping[key] = item.path
            }
        }

        guard appliedAny else { return }

        // Keep Change Automatically as-is; if on, restart the timer from now.
        // Clear any old "Kept" pin and continue sequential order from this picture.
        let updatedAutoDate: Date? = settings.changeAutomatically ? now : nil
        settingsStore.recordWallpaperChange(
            mapping: updatedMapping,
            sequentialPath: item.path,
            autoChangeDate: updatedAutoDate,
            clearPin: true
        )
        lastAppliedDate = now
        lastErrorMessage = nil
        syncSchedulerTimer()
    }

    func nextWallpaper() {
        _ = performWallpaperAdvance(isAutomatic: false, now: Date())
    }

    @discardableResult
    func performAutomaticChangeIfDue(now: Date = Date()) -> Bool {
        let settings = settingsStore.settings
        guard settings.changeAutomatically else { return false }
        guard settings.pinnedWallpaperPath == nil else { return false }
        guard !library.wallpapers.isEmpty else { return false }

        guard let lastDate = settings.lastAutoChangeDate else {
            settingsStore.markAutoChangePerformed(at: now)
            return false
        }

        let elapsed = now.timeIntervalSince(lastDate)
        guard elapsed >= settings.changeInterval.timeInterval else {
            return false
        }

        return performWallpaperAdvance(isAutomatic: true, now: now)
    }

    func reapplyCurrentWallpapers(force: Bool = false) {
        let settings = settingsStore.settings
        let screens = ScreenIdentifier.orderedScreens()
        guard !screens.isEmpty else { return }

        let fm = FileManager.default
        var updatedMapping = settings.activeWallpaperPathsByScreen
        var mappingChanged = false

        if let pinnedPath = settings.pinnedWallpaperPath, fm.fileExists(atPath: pinnedPath) {
            let pinnedURL = URL(fileURLWithPath: pinnedPath)
            for screen in screens {
                let key = ScreenIdentifier.key(for: screen)
                _ = applyWallpaper(url: pinnedURL, to: screen, force: force)
                if updatedMapping[key] != pinnedPath {
                    updatedMapping[key] = pinnedPath
                    mappingChanged = true
                }
            }
            if mappingChanged {
                settingsStore.setActiveWallpapers(updatedMapping)
            }
            return
        }

        if !settings.differentPerScreen {
            guard let sharedPath = firstExistingSavedPath(for: screens, in: updatedMapping) else {
                return
            }
            let sharedURL = URL(fileURLWithPath: sharedPath)
            for screen in screens {
                let key = ScreenIdentifier.key(for: screen)
                _ = applyWallpaper(url: sharedURL, to: screen, force: force)
                if updatedMapping[key] != sharedPath {
                    updatedMapping[key] = sharedPath
                    mappingChanged = true
                }
            }
            if mappingChanged {
                settingsStore.setActiveWallpapers(updatedMapping)
            }
            return
        }

        // Different picture per screen: keep each screen's saved wallpaper, and assign one to any newly connected screen.
        let pool = activeCandidatePool()
        var usedOnConnectedScreens = Set<String>()
        for screen in screens {
            let key = ScreenIdentifier.key(for: screen)
            if let path = updatedMapping[key], fm.fileExists(atPath: path) {
                usedOnConnectedScreens.insert(path)
            }
        }

        for screen in screens {
            let key = ScreenIdentifier.key(for: screen)
            if let savedPath = updatedMapping[key], fm.fileExists(atPath: savedPath) {
                _ = applyWallpaper(url: URL(fileURLWithPath: savedPath), to: screen, force: force)
            } else if let picked = pickWallpaperForNewScreen(from: pool, avoiding: usedOnConnectedScreens) {
                _ = applyWallpaper(url: picked.url, to: screen, force: true)
                updatedMapping[key] = picked.path
                usedOnConnectedScreens.insert(picked.path)
                mappingChanged = true
            }
        }

        if mappingChanged {
            settingsStore.setActiveWallpapers(updatedMapping)
        }
    }

    func shutdown() {
        stopSchedulerTimer()
        wakeWorkItem?.cancel()
        wakeWorkItem = nil
        screenChangeWorkItem?.cancel()
        screenChangeWorkItem = nil
        spaceChangeWorkItem?.cancel()
        spaceChangeWorkItem = nil

        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            wsCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let defaultCenter = NotificationCenter.default
        for observer in defaultCenterObservers {
            defaultCenter.removeObserver(observer)
        }
        defaultCenterObservers.removeAll()
    }

    // MARK: - Selection & Application

    private func activeCandidatePool() -> [WallpaperItem] {
        let all = library.wallpapers
        guard !all.isEmpty else {
            favoritesFallbackNotice = nil
            return []
        }

        if settingsStore.settings.favoritesOnly {
            let favorites = library.favoriteWallpapers
            if !favorites.isEmpty {
                favoritesFallbackNotice = nil
                return favorites
            } else {
                favoritesFallbackNotice = "No favorite pictures yet — using all wallpapers."
                return all
            }
        } else {
            favoritesFallbackNotice = nil
            return all
        }
    }

    private func updateFavoritesFallbackNotice() {
        _ = activeCandidatePool()
    }

    @discardableResult
    private func performWallpaperAdvance(isAutomatic: Bool, now: Date) -> Bool {
        let pool = activeCandidatePool()
        guard !pool.isEmpty else { return false }

        let screens = ScreenIdentifier.orderedScreens()
        guard !screens.isEmpty else { return false }

        let settings = settingsStore.settings
        let screenKeys = screens.map { ScreenIdentifier.key(for: $0) }
        var assignedByKey: [String: WallpaperItem] = [:]
        var nextSequentialPath: String?

        if !settings.differentPerScreen || screens.count == 1 {
            let chosen = chooseSingleNextItem(from: pool, settings: settings)
            for key in screenKeys {
                assignedByKey[key] = chosen
            }
            nextSequentialPath = chosen.path
        } else {
            let chosenItems = chooseMultipleNextItems(
                count: screens.count,
                screenKeys: screenKeys,
                from: pool,
                settings: settings
            )
            for (index, key) in screenKeys.enumerated() {
                assignedByKey[key] = chosenItems[index]
            }
            nextSequentialPath = chosenItems.last?.path
        }

        var updatedMapping: [String: String] = settings.differentPerScreen
            ? settings.activeWallpaperPathsByScreen
            : [:]

        var appliedAny = false
        for (index, screen) in screens.enumerated() {
            let key = screenKeys[index]
            guard let item = assignedByKey[key] else { continue }
            if applyWallpaper(url: item.url, to: screen, force: true) {
                appliedAny = true
            }
            updatedMapping[key] = item.path
        }

        guard appliedAny else { return false }

        let updatedAutoDate: Date? = (isAutomatic || settings.changeAutomatically) ? now : nil
        settingsStore.recordWallpaperChange(
            mapping: updatedMapping,
            sequentialPath: nextSequentialPath,
            autoChangeDate: updatedAutoDate,
            clearPin: true
        )
        lastAppliedDate = now
        lastErrorMessage = nil
        return true
    }

    private func chooseSingleNextItem(from pool: [WallpaperItem], settings: AppSettings) -> WallpaperItem {
        if pool.count == 1 {
            return pool[0]
        }

        if settings.shuffle {
            let currentPaths = currentWallpaperPaths
            let alternatives = pool.filter { !currentPaths.contains($0.path) }
            if let picked = alternatives.randomElement() {
                return picked
            }
            return pool.randomElement() ?? pool[0]
        }

        let referencePath = settings.lastSequentialPath ?? primaryActiveWallpaperPath
        if let referencePath,
           let currentIndex = pool.firstIndex(where: { $0.path == referencePath }) {
            return pool[(currentIndex + 1) % pool.count]
        }
        return pool[0]
    }

    private func chooseMultipleNextItems(
        count: Int,
        screenKeys: [String],
        from pool: [WallpaperItem],
        settings: AppSettings
    ) -> [WallpaperItem] {
        if pool.count == 1 {
            return Array(repeating: pool[0], count: count)
        }

        if settings.shuffle {
            var remaining = pool.shuffled()
            var result: [WallpaperItem] = []
            result.reserveCapacity(count)

            for key in screenKeys {
                let currentPath = settings.activeWallpaperPathsByScreen[key]
                if remaining.isEmpty {
                    remaining = pool.shuffled()
                }

                if let preferredIndex = remaining.firstIndex(where: { $0.path != currentPath }) {
                    result.append(remaining.remove(at: preferredIndex))
                } else {
                    result.append(remaining.removeFirst())
                }
            }
            return result
        }

        // Sequential by filename across screens
        let referencePath = settings.lastSequentialPath ?? primaryActiveWallpaperPath
        let startIndex: Int
        if let referencePath,
           let currentIndex = pool.firstIndex(where: { $0.path == referencePath }) {
            startIndex = (currentIndex + 1) % pool.count
        } else {
            startIndex = 0
        }

        var result: [WallpaperItem] = []
        result.reserveCapacity(count)
        for offset in 0..<count {
            result.append(pool[(startIndex + offset) % pool.count])
        }
        return result
    }

    private func pickWallpaperForNewScreen(
        from pool: [WallpaperItem],
        avoiding usedPaths: Set<String>
    ) -> WallpaperItem? {
        guard !pool.isEmpty else { return nil }
        let unused = pool.filter { !usedPaths.contains($0.path) }
        if settingsStore.settings.shuffle {
            return unused.randomElement() ?? pool.randomElement()
        }
        return unused.first ?? pool.first
    }

    private func firstExistingSavedPath(
        for screens: [NSScreen],
        in mapping: [String: String]
    ) -> String? {
        let fm = FileManager.default
        for screen in screens {
            let key = ScreenIdentifier.key(for: screen)
            if let path = mapping[key], fm.fileExists(atPath: path) {
                return path
            }
        }
        for path in mapping.values where fm.fileExists(atPath: path) {
            return path
        }
        return nil
    }

    @discardableResult
    private func applyWallpaper(url: URL, to screen: NSScreen, force: Bool) -> Bool {
        let workspace = NSWorkspace.shared
        let targetURL = url.standardizedFileURL

        if !force,
           let existingURL = workspace.desktopImageURL(for: screen)?.standardizedFileURL,
           existingURL == targetURL {
            return true
        }

        do {
            let options = workspace.desktopImageOptions(for: screen) ?? [:]
            try workspace.setDesktopImageURL(targetURL, for: screen, options: options)
            return true
        } catch {
            lastErrorMessage = "Could not set wallpaper: \(error.localizedDescription)"
            NSLog("MacWallpaperChanger: setDesktopImageURL failed for %@: %@", targetURL.path, error.localizedDescription)
            return false
        }
    }

    // MARK: - Observers & Timer

    private func observeSettingsAndLibrary() {
        settingsStore.$settings
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.updateFavoritesFallbackNotice()
                self.syncSchedulerTimer()
            }
            .store(in: &cancellables)

        library.$wallpapers
            .receive(on: DispatchQueue.main)
            .sink { [weak self] wallpapers in
                guard let self else { return }
                self.updateFavoritesFallbackNotice()
                if !self.didRunStartupScheduleCheck && !wallpapers.isEmpty {
                    self.didRunStartupScheduleCheck = true
                    _ = self.performAutomaticChangeIfDue(now: Date())
                }
            }
            .store(in: &cancellables)
    }

    private func observeSystemEvents() {
        let wsCenter = NSWorkspace.shared.notificationCenter

        let spaceObserver = wsCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scheduleSpaceReapply()
            }
        }
        workspaceObservers.append(spaceObserver)

        let sleepObserver = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.stopSchedulerTimer()
                self.wakeWorkItem?.cancel()
                self.wakeWorkItem = nil
            }
        }
        workspaceObservers.append(sleepObserver)

        let wakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.handleSystemWake()
            }
        }
        workspaceObservers.append(wakeObserver)

        let screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.scheduleScreenParametersReapply()
            }
        }
        defaultCenterObservers.append(screenObserver)
    }

    private func scheduleSpaceReapply() {
        spaceChangeWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.reapplyCurrentWallpapers(force: false)
            }
        }
        spaceChangeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: workItem)
    }

    private func scheduleScreenParametersReapply() {
        screenChangeWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.reapplyCurrentWallpapers(force: false)
            }
        }
        screenChangeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: workItem)
    }

    private func handleSystemWake() {
        stopSchedulerTimer()
        wakeWorkItem?.cancel()

        let workItem = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let didChange = self.performAutomaticChangeIfDue(now: Date())
                if !didChange {
                    self.reapplyCurrentWallpapers(force: false)
                }
                self.syncSchedulerTimer()
            }
        }
        wakeWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0, execute: workItem)
    }

    private func syncSchedulerTimer() {
        if settingsStore.settings.changeAutomatically && settingsStore.settings.pinnedWallpaperPath == nil {
            startSchedulerTimerIfNeeded()
        } else {
            stopSchedulerTimer()
        }
    }

    private func startSchedulerTimerIfNeeded() {
        guard schedulerTimer == nil else { return }
        let timer = Timer(timeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                _ = self?.performAutomaticChangeIfDue(now: Date())
            }
        }
        timer.tolerance = 5.0
        RunLoop.main.add(timer, forMode: .common)
        schedulerTimer = timer
    }

    private func stopSchedulerTimer() {
        schedulerTimer?.invalidate()
        schedulerTimer = nil
    }
}
