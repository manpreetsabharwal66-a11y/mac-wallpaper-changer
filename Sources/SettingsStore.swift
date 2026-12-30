import Combine
import Foundation

enum LaunchAtLoginManager {
    static let launchAgentLabel = "com.local.mac-wallpaper-changer"
    static let backgroundLaunchArgument = "--background"

    static var installedAppURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications", isDirectory: true)
            .appendingPathComponent("Mac Wallpaper Changer.app", isDirectory: true)
    }

    static var installedExecutableURL: URL {
        installedAppURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("MacOS", isDirectory: true)
            .appendingPathComponent("MacWallpaperChanger", isDirectory: false)
    }

    static var expectedProgramArguments: [String] {
        [installedExecutableURL.path, backgroundLaunchArgument]
    }

    static var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(launchAgentLabel).plist", isDirectory: false)
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: launchAgentURL.path)
    }

    static func needsUpdate() -> Bool {
        guard isEnabled else { return false }
        guard let data = try? Data(contentsOf: launchAgentURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let args = plist["ProgramArguments"] as? [String] else {
            return true
        }
        return args != expectedProgramArguments
    }

    static func setEnabled(_ enabled: Bool) throws {
        let fm = FileManager.default
        let plistURL = launchAgentURL

        if enabled {
            let agentsDir = plistURL.deletingLastPathComponent()
            try fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)

            let plistDict: [String: Any] = [
                "Label": launchAgentLabel,
                "ProgramArguments": expectedProgramArguments,
                "RunAtLoad": true,
                "KeepAlive": false,
                "LimitLoadToSessionType": "Aqua",
                "ProcessType": "Interactive"
            ]

            let data = try PropertyListSerialization.data(
                fromPropertyList: plistDict,
                format: .xml,
                options: 0
            )
            try data.write(to: plistURL, options: .atomic)
        } else {
            if fm.fileExists(atPath: plistURL.path) {
                try fm.removeItem(at: plistURL)
            }
        }
    }
}

@MainActor
final class SettingsStore: ObservableObject {
    @Published private(set) var settings: AppSettings
    @Published var launchAtLoginError: String?
    @Published private(set) var hasWallhavenAPIKey: Bool
    @Published var wallhavenAPIKeyError: String?
    @Published private(set) var hasUnsplashKey: Bool
    @Published var unsplashKeyError: String?
    private let unsplashKeychain: KeychainStore

    private let settingsFileURL: URL
    private let wallhavenKeychain: KeychainStore

    init(
        settingsFileURL: URL? = nil,
        wallhavenKeychain: KeychainStore = KeychainStore(),
        unsplashKeychain: KeychainStore = KeychainStore(account: KeychainStore.unsplashAccount),
        syncLoginItem: Bool = true
    ) {
        self.wallhavenKeychain = wallhavenKeychain
        self.unsplashKeychain = unsplashKeychain
        self.hasUnsplashKey = unsplashKeychain.hasStoredValue()
        if let customURL = settingsFileURL {
            self.settingsFileURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            let appDir = appSupport.appendingPathComponent("Mac Wallpaper Changer", isDirectory: true)
            self.settingsFileURL = appDir.appendingPathComponent("settings.json", isDirectory: false)
        }

        var loaded = Self.loadFromDisk(url: self.settingsFileURL) ?? AppSettings.makeDefault()

        let hasKey = wallhavenKeychain.hasStoredValue()
        self.hasWallhavenAPIKey = hasKey
        if loaded.wallhavenPurity.requiresAPIKey && !hasKey {
            loaded.wallhavenPurity = .safe
        }

        if syncLoginItem {
            // Keep launchAtLogin in sync with the LaunchAgent file on disk, and upgrade old startup files.
            let agentExists = LaunchAtLoginManager.isEnabled
            if loaded.launchAtLogin && !agentExists {
                do {
                    try LaunchAtLoginManager.setEnabled(true)
                } catch {
                    loaded.launchAtLogin = false
                }
            } else if !loaded.launchAtLogin && agentExists {
                loaded.launchAtLogin = true
                if LaunchAtLoginManager.needsUpdate() {
                    try? LaunchAtLoginManager.setEnabled(true)
                }
            } else if loaded.launchAtLogin && agentExists && LaunchAtLoginManager.needsUpdate() {
                try? LaunchAtLoginManager.setEnabled(true)
            }
        }

        self.settings = loaded
        saveToDisk()
    }

    var folderURL: URL {
        URL(fileURLWithPath: settings.folderPath, isDirectory: true)
    }

    var favoritePathSet: Set<String> {
        Set(settings.favoritePaths)
    }

    func isFavorite(_ path: String) -> Bool {
        favoritePathSet.contains(path)
    }

    func setFolderURL(_ url: URL) {
        let normalizedPath = url.standardizedFileURL.path
        guard settings.folderPath != normalizedPath else { return }
        settings.folderPath = normalizedPath
        settings.lastSequentialPath = nil
        saveToDisk()
    }

    func setChangeAutomatically(_ enabled: Bool) {
        guard settings.changeAutomatically != enabled else { return }
        settings.changeAutomatically = enabled
        if enabled {
            // Enabling automatic changes unpins a fixed wallpaper and starts a fresh timer from now.
            settings.pinnedWallpaperPath = nil
            settings.lastAutoChangeDate = Date()
        }
        saveToDisk()
    }

    func setChangeInterval(_ interval: ChangeInterval) {
        guard settings.changeInterval != interval else { return }
        settings.changeInterval = interval
        saveToDisk()
    }

    func setShuffle(_ enabled: Bool) {
        guard settings.shuffle != enabled else { return }
        settings.shuffle = enabled
        saveToDisk()
    }

    func setDifferentPerScreen(_ enabled: Bool) {
        guard settings.differentPerScreen != enabled else { return }
        settings.differentPerScreen = enabled
        saveToDisk()
    }

    func setFavoritesOnly(_ enabled: Bool) {
        guard settings.favoritesOnly != enabled else { return }
        settings.favoritesOnly = enabled
        saveToDisk()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            try LaunchAtLoginManager.setEnabled(enabled)
            settings.launchAtLogin = enabled
            saveToDisk()
        } catch {
            launchAtLoginError = "Could not update launch at login: \(error.localizedDescription)"
            settings.launchAtLogin = LaunchAtLoginManager.isEnabled
        }
    }

    func setWallpaperSource(_ source: WallpaperSource) {
        guard settings.wallpaperSource != source else { return }
        settings.wallpaperSource = source
        saveToDisk()
    }

    func setWallhavenPurity(_ purity: WallhavenPurity) {
        if purity.requiresAPIKey && !hasWallhavenAPIKey {
            wallhavenAPIKeyError = "Save a Wallhaven API key first to enable NSFW search."
            return
        }
        guard settings.wallhavenPurity != purity else { return }
        settings.wallhavenPurity = purity
        wallhavenAPIKeyError = nil
        saveToDisk()
    }

    func wallhavenAPIKey() -> String? {
        wallhavenKeychain.loadString()
    }

    @discardableResult
    func saveWallhavenAPIKey(_ rawKey: String) -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            wallhavenAPIKeyError = "Paste your Wallhaven API key before saving."
            return false
        }
        do {
            try wallhavenKeychain.saveString(trimmed)
            hasWallhavenAPIKey = true
            wallhavenAPIKeyError = nil
            return true
        } catch {
            wallhavenAPIKeyError = error.localizedDescription
            hasWallhavenAPIKey = wallhavenKeychain.hasStoredValue()
            return false
        }
    }

    func clearWallhavenAPIKey() {
        do {
            try wallhavenKeychain.delete()
            hasWallhavenAPIKey = false
            wallhavenAPIKeyError = nil
            if settings.wallhavenPurity.requiresAPIKey {
                settings.wallhavenPurity = .safe
                saveToDisk()
            }
        } catch {
            wallhavenAPIKeyError = error.localizedDescription
        }
    }

    func setWallhavenFilters(_ filters: WallhavenFilters) {
        guard !filters.categories.isEmpty, settings.wallhavenFilters != filters else { return }
        settings.wallhavenFilters = filters
        saveToDisk()
    }

    func unsplashAccessKey() -> String? {
        unsplashKeychain.loadString()
    }

    @discardableResult
    func saveUnsplashKey(_ input: String) -> Bool {
        do {
            let key = try UnsplashClient.checkedKey(input)
            try unsplashKeychain.saveString(key)
            hasUnsplashKey = true
            unsplashKeyError = nil
            return true
        } catch {
            unsplashKeyError = error.localizedDescription
            return false
        }
    }

    func clearUnsplashKey() {
        do {
            try unsplashKeychain.delete()
            hasUnsplashKey = false
            unsplashKeyError = nil
        } catch {
            unsplashKeyError = error.localizedDescription
        }
    }

    func forgetWallpaper(at path: String) {
        var updated = settings
        updated.favoritePaths.removeAll { $0 == path }
        if updated.pinnedWallpaperPath == path { updated.pinnedWallpaperPath = nil }
        if updated.lastSequentialPath == path { updated.lastSequentialPath = nil }
        updated.activeWallpaperPathsByScreen = updated.activeWallpaperPathsByScreen.filter { $0.value != path }
        guard updated != settings else { return }
        settings = updated
        saveToDisk()
    }

    func toggleFavorite(_ path: String) {
        if let index = settings.favoritePaths.firstIndex(of: path) {
            settings.favoritePaths.remove(at: index)
        } else {
            settings.favoritePaths.append(path)
        }
        saveToDisk()
    }

    func pinWallpaper(_ path: String) {
        settings.pinnedWallpaperPath = path
        settings.changeAutomatically = false
        settings.lastSequentialPath = path
        saveToDisk()
    }

    func clearPinnedWallpaper() {
        guard settings.pinnedWallpaperPath != nil else { return }
        settings.pinnedWallpaperPath = nil
        saveToDisk()
    }

    func setActiveWallpaper(_ path: String, forScreenKey screenKey: String) {
        settings.activeWallpaperPathsByScreen[screenKey] = path
        saveToDisk()
    }

    func setActiveWallpapers(_ mapping: [String: String]) {
        settings.activeWallpaperPathsByScreen = mapping
        saveToDisk()
    }

    func activeWallpaperPath(forScreenKey screenKey: String) -> String? {
        settings.activeWallpaperPathsByScreen[screenKey]
    }

    func recordWallpaperChange(
        mapping: [String: String],
        sequentialPath: String?,
        autoChangeDate: Date?,
        clearPin: Bool
    ) {
        if clearPin {
            settings.pinnedWallpaperPath = nil
        }
        settings.activeWallpaperPathsByScreen = mapping
        if let sequentialPath {
            settings.lastSequentialPath = sequentialPath
        }
        if let autoChangeDate {
            settings.lastAutoChangeDate = autoChangeDate
        }
        saveToDisk()
    }

    func markAutoChangePerformed(at date: Date = Date()) {
        settings.lastAutoChangeDate = date
        saveToDisk()
    }

    nonisolated static func sortWallpapersByFileName(_ items: [WallpaperItem]) -> [WallpaperItem] {
        items.sorted { lhs, rhs in
            let nameOrder = lhs.fileName.localizedStandardCompare(rhs.fileName)
            if nameOrder != .orderedSame {
                return nameOrder == .orderedAscending
            }
            return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
        }
    }

    private func saveToDisk() {
        do {
            let directory = settingsFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(settings)
            try data.write(to: settingsFileURL, options: .atomic)
        } catch {
            NSLog("MacWallpaperChanger: Failed to save settings: %@", error.localizedDescription)
        }
    }

    private static func loadFromDisk(url: URL) -> AppSettings? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AppSettings.self, from: data)
        } catch {
            NSLog("MacWallpaperChanger: Failed to load settings: %@", error.localizedDescription)
            backupUnreadableSettings(at: url)
            return nil
        }
    }

    private static func backupUnreadableSettings(at url: URL) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timestamp = formatter.string(from: Date())

        let directory = url.deletingLastPathComponent()
        var backupURL = directory.appendingPathComponent("settings-backup-\(timestamp).json")
        var suffix = 1
        while fm.fileExists(atPath: backupURL.path) {
            backupURL = directory.appendingPathComponent("settings-backup-\(timestamp)-\(suffix).json")
            suffix += 1
        }

        do {
            try fm.copyItem(at: url, to: backupURL)
            NSLog("MacWallpaperChanger: Saved backup of unreadable settings to %@", backupURL.path)
        } catch {
            do {
                try fm.moveItem(at: url, to: backupURL)
                NSLog("MacWallpaperChanger: Moved unreadable settings to %@", backupURL.path)
            } catch {
                NSLog("MacWallpaperChanger: Could not back up unreadable settings: %@", error.localizedDescription)
            }
        }
    }
}
