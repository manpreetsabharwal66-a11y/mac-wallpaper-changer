import AppKit
import Combine
import Darwin
import Foundation
import ImageIO

final class ThumbnailCache {
    private let cache: NSCache<NSString, NSImage>
    private let queue: OperationQueue

    init() {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 350
        cache.totalCostLimit = 90 * 1024 * 1024
        self.cache = cache

        let queue = OperationQueue()
        queue.name = "com.local.mac-wallpaper-changer.thumbnails"
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        self.queue = queue
    }

    func cacheKey(for item: WallpaperItem, maxPixelSize: Int) -> NSString {
        let timestamp = item.modificationDate.timeIntervalSince1970
        return "\(item.path)|\(timestamp)|\(maxPixelSize)" as NSString
    }

    func cachedThumbnail(for item: WallpaperItem, maxPixelSize: Int) -> NSImage? {
        cache.object(forKey: cacheKey(for: item, maxPixelSize: maxPixelSize))
    }

    @discardableResult
    func loadThumbnail(
        for item: WallpaperItem,
        maxPixelSize: Int,
        completion: @escaping (NSImage?) -> Void
    ) -> Operation? {
        let key = cacheKey(for: item, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key) {
            DispatchQueue.main.async {
                completion(existing)
            }
            return nil
        }

        let operation = BlockOperation()

        operation.addExecutionBlock { [weak self, weak operation] in
            guard let self, let op = operation, !op.isCancelled else { return }

            let image = Self.decodeThumbnail(at: item.url, maxPixelSize: maxPixelSize)

            guard !op.isCancelled else { return }

            if let image {
                let cost = Self.estimatedByteCost(for: image)
                self.cache.setObject(image, forKey: key, cost: cost)
            }

            DispatchQueue.main.async {
                guard !op.isCancelled else { return }
                completion(image)
            }
        }

        queue.addOperation(operation)
        return operation
    }

    func clearCache() {
        queue.cancelAllOperations()
        cache.removeAllObjects()
    }

    private static func decodeThumbnail(at url: URL, maxPixelSize: Int) -> NSImage? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }

        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }

        return NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
    }

    private static func estimatedByteCost(for image: NSImage) -> Int {
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cgImage.bytesPerRow * cgImage.height
        }
        return max(1, Int(image.size.width * image.size.height * 4))
    }
}

// Mutate the watch and debounce state on one queue, including during folder switches.
@MainActor
final class FolderWatcher {
    private var source: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private var replaced = false

    func startWatching(url: URL, onChange: @escaping (_ directoryReplaced: Bool) -> Void) {
        stop()

        let path = url.standardizedFileURL.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            return
        }

        let eventMask: DispatchSource.FileSystemEvent = [.write, .delete, .rename, .extend, .attrib]
        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: eventMask,
            queue: .main
        )

        dispatchSource.setEventHandler { [weak self] in
            guard let self, let flags = self.source?.data else { return }
            self.replaced = self.replaced || !flags.intersection([.rename, .delete]).isEmpty
            self.debounceWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                onChange(self.replaced)
            }
            self.debounceWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: workItem)
        }

        dispatchSource.setCancelHandler {
            close(fd)
        }

        self.source = dispatchSource
        dispatchSource.resume()
    }

    func stop() {
        debounceWorkItem?.cancel()
        debounceWorkItem = nil
        source?.cancel()
        source = nil
        replaced = false
    }

    deinit {
        debounceWorkItem?.cancel()
        source?.cancel()
    }
}

@MainActor
final class WallpaperLibrary: ObservableObject {
    nonisolated static let supportedExtensions: Set<String> = ["jpg", "jpeg", "png", "heic"]

    @Published private(set) var wallpapers: [WallpaperItem] = []
    @Published private(set) var folderMissing: Bool = false
    @Published private(set) var folderErrorMessage: String?

    let thumbnailCache = ThumbnailCache()

    private let settingsStore: SettingsStore
    private let folderWatcher = FolderWatcher()
    private let scanQueue = DispatchQueue(label: "com.local.mac-wallpaper-changer.folder-scan", qos: .userInitiated)
    private var cancellables = Set<AnyCancellable>()
    private var scanGeneration: Int = 0
    private var followUpRescanWorkItem: DispatchWorkItem?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore

        settingsStore.$settings
            .map(\.folderPath)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.thumbnailCache.clearCache()
                self.reloadAndWatch()
            }
            .store(in: &cancellables)

        reloadAndWatch()
    }

    var currentFolderURL: URL {
        settingsStore.folderURL
    }

    var favoriteWallpapers: [WallpaperItem] {
        let favorites = settingsStore.favoritePathSet
        return wallpapers.filter { favorites.contains($0.path) }
    }

    func reloadAndWatch() {
        ensureDefaultFolderExistsIfNeeded()
        followUpRescanWorkItem?.cancel()
        startWatchingCurrentFolder()
        reloadWallpapers()
    }

    func ensureDefaultFolderExistsIfNeeded() {
        let currentPath = settingsStore.folderURL.standardizedFileURL.path
        let defaultPath = AppSettings.defaultFolderURL().standardizedFileURL.path
        guard currentPath == defaultPath else { return }

        let fm = FileManager.default
        if !fm.fileExists(atPath: defaultPath) {
            do {
                try fm.createDirectory(at: AppSettings.defaultFolderURL(), withIntermediateDirectories: true)
            } catch {
                folderErrorMessage = "Could not create default folder: \(error.localizedDescription)"
            }
        }
    }

    @discardableResult
    func moveToTrash(_ item: WallpaperItem) throws -> URL? {
        let fm = FileManager.default
        // A Finder change can arrive while the confirmation dialog is open.
        guard item.url.deletingLastPathComponent().standardizedFileURL.path == currentFolderURL.standardizedFileURL.path,
              wallpapers.contains(item), let number = item.fileNumber,
              let attributes = try? fm.attributesOfItem(atPath: item.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.systemFileNumber] as? NSNumber)?.uint64Value == number,
              attributes[.modificationDate] as? Date == item.modificationDate else {
            reloadWallpapers()
            throw CocoaError(.fileReadNoSuchFile)
        }
        var destination: NSURL?
        try fm.trashItem(at: item.url, resultingItemURL: &destination)
        scanGeneration += 1
        wallpapers.removeAll { $0.path == item.path }
        settingsStore.forgetWallpaper(at: item.path)
        reloadWallpapers()
        return destination as URL?
    }

    func reloadWallpapers() {
        scanGeneration += 1
        let expectedGeneration = scanGeneration
        ensureDefaultFolderExistsIfNeeded()

        let folderURL = settingsStore.folderURL
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let exists = fm.fileExists(atPath: folderURL.path, isDirectory: &isDir)

        guard exists && isDir.boolValue else {
            folderMissing = true
            folderErrorMessage = "The selected wallpaper folder could not be found."
            wallpapers = []
            return
        }

        folderMissing = false
        folderErrorMessage = nil

        scanQueue.async { [weak self] in
            let result = Self.scanFolder(at: folderURL)
            Task { @MainActor [weak self] in
                guard let self, self.scanGeneration == expectedGeneration else { return }
                switch result {
                case .success(let items):
                    self.wallpapers = items
                    self.folderErrorMessage = nil
                case .failure(let error):
                    self.wallpapers = []
                    self.folderErrorMessage = "Could not read folder: \(error.localizedDescription)"
                }
            }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Choose Wallpaper Folder"
        panel.message = "Select a folder containing JPG, PNG, or HEIC images."
        panel.prompt = "Choose Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        let fm = FileManager.default
        if fm.fileExists(atPath: currentFolderURL.path) {
            panel.directoryURL = currentFolderURL
        } else {
            panel.directoryURL = AppSettings.defaultFolderURL().deletingLastPathComponent()
        }

        if panel.runModal() == .OK, let selectedURL = panel.url {
            settingsStore.setFolderURL(selectedURL)
        }
    }

    func openCurrentFolderInFinder() {
        ensureDefaultFolderExistsIfNeeded()
        let url = currentFolderURL
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.open(url.deletingLastPathComponent())
        }
    }

    func item(forPath path: String) -> WallpaperItem? {
        wallpapers.first { $0.path == path }
    }

    private func startWatchingCurrentFolder() {
        let folderURL = settingsStore.folderURL
        // Watch the nearest surviving ancestor until a missing folder is restored.
        var watchURL = folderURL
        var isDir: ObjCBool = false
        while !FileManager.default.fileExists(atPath: watchURL.path, isDirectory: &isDir) || !isDir.boolValue {
            let parent = watchURL.deletingLastPathComponent()
            guard parent.path != watchURL.path else { folderWatcher.stop(); return }
            watchURL = parent
        }
        let waitingForFolder = watchURL.path != folderURL.path
        folderWatcher.startWatching(url: watchURL) { [weak self] replaced in
            guard let self, self.currentFolderURL.path == folderURL.path else { return }
            if replaced || waitingForFolder {
                self.reloadAndWatch()
                return
            }
            self.reloadWallpapers()
            // A copy can still be in progress when its directory entry appears.
            self.followUpRescanWorkItem?.cancel()
            let followUp = DispatchWorkItem { [weak self] in self?.reloadWallpapers() }
            self.followUpRescanWorkItem = followUp
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: followUp)
        }
    }

    private nonisolated static func scanFolder(at folderURL: URL) -> Result<[WallpaperItem], Error> {
        let fm = FileManager.default
        let resourceKeys: Set<URLResourceKey> = [
            .isDirectoryKey,
            .isRegularFileKey,
            .contentModificationDateKey
        ]

        do {
            let urls = try fm.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: Array(resourceKeys),
                options: [.skipsHiddenFiles]
            )

            var items: [WallpaperItem] = []
            items.reserveCapacity(urls.count)

            for fileURL in urls {
                let ext = fileURL.pathExtension.lowercased()
                guard supportedExtensions.contains(ext) else { continue }

                let values = try? fileURL.resourceValues(forKeys: resourceKeys)
                guard values?.isRegularFile == true,
                      let attributes = try? fm.attributesOfItem(atPath: fileURL.path) else { continue }

                let normalizedURL = fileURL.standardizedFileURL
                let item = WallpaperItem(
                    path: normalizedURL.path,
                    fileName: normalizedURL.lastPathComponent,
                    modificationDate: attributes[.modificationDate] as? Date ?? Date.distantPast,
                    fileNumber: (attributes[.systemFileNumber] as? NSNumber)?.uint64Value,
                    credit: PhotoCredit.read(from: fileURL)
                )
                items.append(item)
            }

            return .success(SettingsStore.sortWallpapersByFileName(items))
        } catch {
            return .failure(error)
        }
    }
}
