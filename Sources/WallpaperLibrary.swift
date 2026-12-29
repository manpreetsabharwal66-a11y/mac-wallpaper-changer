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
        let timestamp = Int64(item.modificationDate.timeIntervalSince1970)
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
        weak var weakOp = operation

        operation.addExecutionBlock { [weak self] in
            guard let self, let op = weakOp, !op.isCancelled else { return }

            let image = Self.decodeThumbnail(at: item.url, maxPixelSize: maxPixelSize)

            guard !op.isCancelled else { return }

            if let image {
                let cost = Self.estimatedByteCost(for: image)
                self.cache.setObject(image, forKey: key, cost: cost)
            }

            DispatchQueue.main.async {
                guard weakOp?.isCancelled != true else { return }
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

final class FolderWatcher {
    private let watchQueue = DispatchQueue(label: "com.local.mac-wallpaper-changer.folder-watcher", qos: .utility)
    private var source: DispatchSourceFileSystemObject?
    private var debounceWorkItem: DispatchWorkItem?
    private var watchedPath: String?

    func startWatching(url: URL, onChange: @escaping (_ directoryReplaced: Bool) -> Void) {
        stop()

        let path = url.standardizedFileURL.path
        let fd = open(path, O_EVTONLY)
        guard fd >= 0 else {
            return
        }

        watchedPath = path
        let eventMask: DispatchSource.FileSystemEvent = [.write, .delete, .rename, .extend, .attrib]
        let dispatchSource = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: eventMask,
            queue: watchQueue
        )

        dispatchSource.setEventHandler { [weak self] in
            guard let self else { return }
            let flags = dispatchSource.data
            let directoryReplaced = flags.contains(.delete) || flags.contains(.rename)

            self.debounceWorkItem?.cancel()
            let workItem = DispatchWorkItem {
                DispatchQueue.main.async {
                    onChange(directoryReplaced)
                }
            }
            self.debounceWorkItem = workItem
            self.watchQueue.asyncAfter(deadline: .now() + 0.35, execute: workItem)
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
        watchedPath = nil
    }

    deinit {
        stop()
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
        reloadWallpapers()
        startWatchingCurrentFolder()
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

    func reloadWallpapers() {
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

        scanGeneration += 1
        let expectedGeneration = scanGeneration

        scanQueue.async {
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
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folderURL.path, isDirectory: &isDir), isDir.boolValue else {
            folderWatcher.stop()
            return
        }

        folderWatcher.startWatching(url: folderURL) { [weak self] directoryReplaced in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.reloadWallpapers()

                // Schedule one gentle follow-up scan in case large files were still finishing a copy.
                self.followUpRescanWorkItem?.cancel()
                let followUp = DispatchWorkItem { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.reloadWallpapers()
                        if directoryReplaced {
                            self.startWatchingCurrentFolder()
                        }
                    }
                }
                self.followUpRescanWorkItem = followUp
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: followUp)

                if directoryReplaced {
                    self.startWatchingCurrentFolder()
                }
            }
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
                if values?.isDirectory == true { continue }

                let normalizedURL = fileURL.standardizedFileURL
                let item = WallpaperItem(
                    path: normalizedURL.path,
                    fileName: normalizedURL.lastPathComponent,
                    modificationDate: values?.contentModificationDate ?? Date.distantPast
                )
                items.append(item)
            }

            return .success(SettingsStore.sortWallpapersByFileName(items))
        } catch {
            return .failure(error)
        }
    }
}
