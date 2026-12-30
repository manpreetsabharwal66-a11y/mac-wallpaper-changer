import AppKit
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct WallpaperSearchResult: Identifiable, Hashable, Sendable {
    let id: String
    let source: WallpaperSource
    let imageURL: URL
    let thumbnailURL: URL
    let pageURL: URL
    let width: Int
    let height: Int
    let title: String?
    var credit: PhotoCredit? = nil
    var downloadLocation: URL? = nil

    var dimensionsText: String {
        "\(width) × \(height)"
    }

    var pageHostDisplay: String {
        pageURL.host ?? pageURL.absoluteString
    }
}

struct SearchHistory: Codable {
    var nextPage = 1
    var displayed: [String] = []
    var updated = Date()

    static func key(source: WallpaperSource, keyword: String, purity: WallhavenPurity, filters: WallhavenFilters) -> String {
        let normalized = keyword.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let scope = source == .wallhaven ? "\(purity.rawValue):\(filters.bitmask):\(filters.sorting.rawValue)" : ""
        let query = "\(source.rawValue):\(scope):\(normalized)"
        return Data(SHA256.hash(data: Data(query.utf8))).base64EncodedString()
    }
}

struct DownloadHistoryData: Codable {
    var searches: [String: SearchHistory] = [:]
    var downloadedURLs: [String]
    var downloadedContentHashes: [String]
    var completedPageOffsets: [String: Int]

    init(
        downloadedURLs: [String] = [],
        downloadedContentHashes: [String] = [],
        completedPageOffsets: [String: Int] = [:]
    ) {
        self.downloadedURLs = downloadedURLs
        self.downloadedContentHashes = downloadedContentHashes
        self.completedPageOffsets = completedPageOffsets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        searches = try container.decodeIfPresent([String: SearchHistory].self, forKey: .searches) ?? [:]
        self.downloadedURLs = try container.decodeIfPresent([String].self, forKey: .downloadedURLs) ?? []
        self.downloadedContentHashes = try container.decodeIfPresent([String].self, forKey: .downloadedContentHashes) ?? []
        self.completedPageOffsets = try container.decodeIfPresent([String: Int].self, forKey: .completedPageOffsets) ?? [:]
    }
}

final class DownloadHistoryStore {
    private let fileURL: URL
    private var downloadedURLSet: Set<String>
    private var downloadedHashSet: Set<String>
    private var searches: [String: SearchHistory]
    private var completedPageOffsets: [String: Int]

    init(fileURL: URL? = nil) {
        if let customURL = fileURL {
            self.fileURL = customURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            let appDir = appSupport.appendingPathComponent("Mac Wallpaper Changer", isDirectory: true)
            self.fileURL = appDir.appendingPathComponent("downloaded-wallpapers.json", isDirectory: false)
        }

        let loaded = Self.load(from: self.fileURL)
        self.searches = loaded.searches
        self.downloadedURLSet = Set(loaded.downloadedURLs)
        self.downloadedHashSet = Set(loaded.downloadedContentHashes)
        self.completedPageOffsets = loaded.completedPageOffsets
    }

    func hasDownloadedURL(_ normalizedURL: String) -> Bool {
        downloadedURLSet.contains(normalizedURL)
    }

    func hasDownloadedHash(_ sha256Hex: String) -> Bool {
        downloadedHashSet.contains(sha256Hex)
    }

    func recordDownload(normalizedURL: String, sha256Hex: String) {
        let insertedURL = downloadedURLSet.insert(normalizedURL).inserted
        let insertedHash = downloadedHashSet.insert(sha256Hex).inserted
        if insertedURL || insertedHash {
            save()
        }
    }

    func history(for key: String) -> SearchHistory {
        searches[key] ?? SearchHistory()
    }

    func recordResults(_ ids: [String], for key: String, nextPage: Int, restart: Bool) {
        var history = restart ? SearchHistory() : self.history(for: key)
        history.displayed = Array((history.displayed + ids).suffix(2000))
        history.nextPage = nextPage
        history.updated = Date()
        searches[key] = history
        if searches.count > 80, let oldest = searches.min(by: { $0.value.updated < $1.value.updated }) {
            searches.removeValue(forKey: oldest.key)
        }
        save()
    }

    private func save() {
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

            var payload = DownloadHistoryData(
                downloadedURLs: downloadedURLSet.sorted(),
                downloadedContentHashes: downloadedHashSet.sorted(),
                completedPageOffsets: completedPageOffsets
            )
            payload.searches = searches
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(payload)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            NSLog("MacWallpaperChanger: Failed to save download history: %@", error.localizedDescription)
        }
    }

    private static func load(from url: URL) -> DownloadHistoryData {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return DownloadHistoryData()
        }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode(DownloadHistoryData.self, from: data)
        } catch {
            NSLog("MacWallpaperChanger: Failed to load download history: %@", error.localizedDescription)
            return DownloadHistoryData()
        }
    }
}

final class RemoteThumbnailCache {
    private let cache: NSCache<NSString, NSImage>
    private let session: URLSession

    init() {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 200
        cache.totalCostLimit = 40 * 1024 * 1024
        self.cache = cache

        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 20
        self.session = URLSession(configuration: config)
    }

    func cachedImage(for url: URL) -> NSImage? {
        cache.object(forKey: url.absoluteString as NSString)
    }

    func loadImage(from url: URL) async -> NSImage? {
        let key = url.absoluteString as NSString
        if let existing = cache.object(forKey: key) {
            return existing
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )

        do {
            let (data, response) = try await session.data(for: request)
            guard !Task.isCancelled,
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let image = NSImage(data: data) else {
                return nil
            }
            cache.setObject(image, forKey: key, cost: data.count)
            return image
        } catch {
            return nil
        }
    }

    func clear() {
        cache.removeAllObjects()
    }
}

private struct ValidatedWallpaperImage: Sendable {
    let result: WallpaperSearchResult
    let fileData: Data
    let fileExtension: String
    let contentSHA256: String
    let width: Int
    let height: Int
}

private struct DownloadAttemptOutcome: Sendable {
    let result: WallpaperSearchResult
    let image: ValidatedWallpaperImage?
}

private struct SearchSessionState {
    let source: WallpaperSource
    let keyword: String
    let wallhavenPurity: WallhavenPurity
    let filters: WallhavenFilters
    let historyKey: String
    var nextPage: Int
    var previouslyShown: Set<String>
    var repeats: [WallpaperSearchResult] = []
    var bufferedResults: [WallpaperSearchResult] = []
    var shownKeys: Set<String> = []
    var noMoreRemotePages: Bool = false

    var hasMoreAvailable: Bool {
        !bufferedResults.isEmpty || !noMoreRemotePages
    }
}

@MainActor
final class WallpaperDownloader: ObservableObject {
    nonisolated static let resultsPerBatch = 10
    nonisolated static let minimumPixelWidth = 3840
    nonisolated static let minimumPixelHeight = 2160

    private nonisolated static let maxDownloadBytes = 40 * 1024 * 1024
    private nonisolated static let minDownloadBytes = 4_096
    private nonisolated static let maxConcurrentDownloads = 3
    private nonisolated static let maxPagesPerBatchFetch = 6
    private nonisolated static let imageUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    @Published var searchQuery: String = ""
    @Published private(set) var isShowingSearchResults: Bool = false
    @Published private(set) var searchResults: [WallpaperSearchResult] = []
    @Published private(set) var selectedResultIDs: Set<String> = []
    @Published private(set) var savedResultIDs: Set<String> = []
    @Published private(set) var isSearching: Bool = false
    @Published private(set) var isDownloading: Bool = false
    @Published private(set) var progressMessage: String?
    @Published private(set) var statusMessage: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var activeSearchTitle: String = ""
    @Published private(set) var activeSearchSource: WallpaperSource = .wallhaven
    @Published private(set) var canLoadMore: Bool = false

    let thumbnailCache = RemoteThumbnailCache()

    private let settingsStore: SettingsStore
    private let library: WallpaperLibrary
    private let wallhavenClient: WallhavenClient
    private let unsplashClient: UnsplashClient
    private let historyStore: DownloadHistoryStore
    private let imageSession: URLSession

    private var activeTask: Task<Void, Never>?
    private var sessionState: SearchSessionState?

    init(
        settingsStore: SettingsStore,
        library: WallpaperLibrary,
        wallhavenClient: WallhavenClient = WallhavenClient(),
        unsplashClient: UnsplashClient = UnsplashClient(),
        historyStore: DownloadHistoryStore = DownloadHistoryStore(),
        imageConfiguration: URLSessionConfiguration = .ephemeral
    ) {
        self.settingsStore = settingsStore
        self.library = library
        self.wallhavenClient = wallhavenClient
        self.unsplashClient = unsplashClient
        self.historyStore = historyStore

        let config = imageConfiguration
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.imageSession = URLSession(configuration: config)
    }

    var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isBusy: Bool {
        isSearching || isDownloading
    }

    var canStartSearch: Bool {
        !isBusy && !trimmedQuery.isEmpty
    }

    var selectableResults: [WallpaperSearchResult] {
        searchResults.filter { !savedResultIDs.contains($0.id) }
    }

    var selectedCount: Int {
        selectedResultIDs.count
    }

    var canDownloadSelected: Bool {
        !isBusy && !selectedResultIDs.isEmpty
    }

    // MARK: - Selection

    func isSelected(_ result: WallpaperSearchResult) -> Bool {
        selectedResultIDs.contains(result.id)
    }

    func isSaved(_ result: WallpaperSearchResult) -> Bool {
        savedResultIDs.contains(result.id)
    }

    func toggleSelection(for result: WallpaperSearchResult) {
        guard !isDownloading, !savedResultIDs.contains(result.id) else { return }
        if selectedResultIDs.contains(result.id) {
            selectedResultIDs.remove(result.id)
        } else {
            selectedResultIDs.insert(result.id)
        }
    }

    func selectAllAvailable() {
        guard !isDownloading else { return }
        for result in selectableResults {
            selectedResultIDs.insert(result.id)
        }
    }

    func clearSelection() {
        guard !isDownloading else { return }
        selectedResultIDs.removeAll()
    }

    // MARK: - Search & Pagination

    func startSearch() {
        let keyword = trimmedQuery
        guard !keyword.isEmpty else {
            errorMessage = "Enter one or more keywords to search."
            statusMessage = nil
            return
        }
        guard !isBusy else { return }

        let source = settingsStore.settings.wallpaperSource
        let purity = settingsStore.settings.wallhavenPurity
        let filters = settingsStore.settings.wallhavenFilters
        if source == .unsplash && !settingsStore.hasUnsplashKey {
            errorMessage = UnsplashError.missingKey.errorDescription
            statusMessage = nil
            return
        }

        if source == .wallhaven && purity.requiresAPIKey && !settingsStore.hasWallhavenAPIKey {
            errorMessage = WallhavenError.missingAPIKey.errorDescription
            statusMessage = nil
            return
        }

        let key = SearchHistory.key(source: source, keyword: keyword, purity: purity, filters: filters)
        let history = historyStore.history(for: key)
        sessionState = SearchSessionState(
            source: source,
            keyword: keyword,
            wallhavenPurity: purity,
            filters: filters,
            historyKey: key,
            nextPage: history.nextPage,
            previouslyShown: Set(history.displayed)
        )
        searchResults = []
        selectedResultIDs = []
        savedResultIDs = []
        activeSearchTitle = keyword
        activeSearchSource = source
        isShowingSearchResults = true
        canLoadMore = false
        errorMessage = nil
        statusMessage = nil
        isSearching = true
        progressMessage = "Searching \(source.displayName) for \"\(keyword)\"…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.fetchNextBatch(isLoadMore: false)
        }
    }

    func refreshResults() {
        guard !isBusy else { return }
        searchQuery = activeSearchTitle
        startSearch()
    }

    func loadMoreResults() {
        guard !isBusy, let session = sessionState, session.hasMoreAvailable else { return }

        errorMessage = nil
        statusMessage = nil
        isSearching = true
        progressMessage = "Loading 10 more from \(session.source.displayName)…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.fetchNextBatch(isLoadMore: true)
        }
    }

    func closeSearchResults() {
        cancelCurrentOperation()
        isShowingSearchResults = false
        errorMessage = nil
        statusMessage = nil
    }

    func cancelCurrentOperation() {
        activeTask?.cancel()
        activeTask = nil
    }

    func shutdown() {
        activeTask?.cancel()
        activeTask = nil
    }

    @discardableResult
    func openPage(for result: WallpaperSearchResult) -> Bool {
        NSWorkspace.shared.open(result.pageURL)
    }

    func loadLargePreviewImage(for result: WallpaperSearchResult) async -> NSImage? {
        guard let (data, response) = try? await imageSession.data(from: result.imageURL),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              !Task.isCancelled else { return nil }
        return await FullResolutionImage.decode(data)
    }

    func downloadSingle(_ result: WallpaperSearchResult) {
        guard !isBusy, !savedResultIDs.contains(result.id) else { return }

        let targetFolder = settingsStore.folderURL
        let folderWasMissing = library.folderMissing
        do {
            try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            if folderWasMissing {
                library.reloadAndWatch()
            }
        } catch {
            errorMessage = "Could not access the selected folder: \(error.localizedDescription)"
            statusMessage = nil
            return
        }

        let keyword = sessionState?.keyword ?? trimmedQuery
        isDownloading = true
        errorMessage = nil
        statusMessage = nil
        progressMessage = "Downloading 1 wallpaper…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runSelectedDownloads(
                [result],
                keyword: keyword,
                targetFolder: targetFolder
            )
        }
    }

    // MARK: - Download Selected

    func downloadSelected() {
        guard !isBusy else { return }
        let itemsToDownload = searchResults.filter {
            selectedResultIDs.contains($0.id) && !savedResultIDs.contains($0.id)
        }
        guard !itemsToDownload.isEmpty else { return }

        let targetFolder = settingsStore.folderURL
        let folderWasMissing = library.folderMissing
        do {
            try FileManager.default.createDirectory(at: targetFolder, withIntermediateDirectories: true)
            if folderWasMissing {
                library.reloadAndWatch()
            }
        } catch {
            errorMessage = "Could not access the selected folder: \(error.localizedDescription)"
            statusMessage = nil
            return
        }

        let keyword = sessionState?.keyword ?? trimmedQuery
        isDownloading = true
        errorMessage = nil
        statusMessage = nil
        progressMessage = "Downloading 0 of \(itemsToDownload.count)…"

        activeTask = Task { [weak self] in
            guard let self else { return }
            await self.runSelectedDownloads(
                itemsToDownload,
                keyword: keyword,
                targetFolder: targetFolder
            )
        }
    }

    // MARK: - Private Search Implementation

    private func fetchNextBatch(isLoadMore: Bool) async {
        defer {
            isSearching = false
            progressMessage = nil
            activeTask = nil
        }

        guard var session = sessionState else { return }

        let batchLimit = Self.resultsPerBatch
        var newBatch: [WallpaperSearchResult] = []
        var pagesFetchedThisCall = 0
        var lastError: Error?

        // Shuffle within each relevance-ranked page, keeping higher-ranked pages first.
        // A new search resumes at the first page with unshown candidates.
        drainBuffer(from: &session, into: &newBatch, limit: batchLimit)
        while newBatch.count < batchLimit && !session.noMoreRemotePages && pagesFetchedThisCall < Self.maxPagesPerBatchFetch {
            if Task.isCancelled { break }
            pagesFetchedThisCall += 1
            do {
                let page = try await fetchPage(for: session)
                session.noMoreRemotePages = session.nextPage >= page.lastPage
                session.nextPage += 1
                let sortedByFavorites = session.source == .wallhaven && session.filters.sorting == .favorites
                for item in sortedByFavorites ? page.items : page.items.shuffled() {
                    guard !historyStore.hasDownloadedURL(item.id),
                          session.shownKeys.insert(item.id).inserted else { continue }
                    if session.previouslyShown.contains(item.id) {
                        session.repeats.append(item)
                    } else {
                        session.bufferedResults.append(item)
                    }
                }
                drainBuffer(from: &session, into: &newBatch, limit: batchLimit)
            } catch {
                lastError = error
                break
            }
        }

        guard !Task.isCancelled else {
            statusMessage = "Search stopped."
            return
        }

        // Only recycle seen photos after exhausting the query, never within Show 10 More.
        let restart = !isLoadMore && newBatch.isEmpty && session.noMoreRemotePages && !session.repeats.isEmpty
        if restart {
            session.bufferedResults = session.repeats
            session.previouslyShown.removeAll()
            drainBuffer(from: &session, into: &newBatch, limit: batchLimit)
        }
        session.repeats.removeAll()
        sessionState = session
        canLoadMore = session.hasMoreAvailable
        searchResults.append(contentsOf: newBatch)
        if lastError == nil || !newBatch.isEmpty {
            let resumePage = session.noMoreRemotePages || restart ? 1 :
                max(1, session.nextPage - (session.bufferedResults.isEmpty ? 0 : 1))
            historyStore.recordResults(newBatch.map(\.id), for: session.historyKey, nextPage: resumePage, restart: restart)
        }
        if restart {
            statusMessage = "All matches have been shown. Showing previously seen photos in a new order."
            return
        }

        if let lastError {
            let reason = (lastError as? LocalizedError)?.errorDescription
                ?? "\(session.source.displayName) stopped responding. Please try again."
            if newBatch.isEmpty {
                errorMessage = reason
            } else {
                statusMessage = "Loaded \(newBatch.count) results. \(reason)"
            }
            return
        }

        if newBatch.isEmpty {
            if canLoadMore {
                statusMessage = "No unseen matches in these pages. Try Show 10 More to continue."
            } else if isLoadMore {
                statusMessage = "No more new 4K landscape wallpapers found for \"\(session.keyword)\"."
            } else {
                errorMessage = "No new 4K landscape wallpapers found on \(session.source.displayName) for \"\(session.keyword)\"."
            }
        } else {
            errorMessage = nil
            let word = newBatch.count == 1 ? "result" : "results"
            if isLoadMore {
                statusMessage = "Added \(newBatch.count) more \(word) (\(searchResults.count) shown)."
            } else {
                statusMessage = "Showing \(newBatch.count) 4K+ landscape \(word). Select the ones you want to download."
            }
        }
    }

    private func drainBuffer(
        from session: inout SearchSessionState,
        into batch: inout [WallpaperSearchResult],
        limit: Int
    ) {
        while batch.count < limit, !session.bufferedResults.isEmpty {
            let item = session.bufferedResults.removeFirst()
            if !historyStore.hasDownloadedURL(item.id) { batch.append(item) }
        }
    }

    private func fetchPage(for session: SearchSessionState) async throws -> (items: [WallpaperSearchResult], lastPage: Int) {
        if session.source == .unsplash {
            return try await unsplashClient.fetchPage(
                keyword: session.keyword, page: session.nextPage, key: settingsStore.unsplashAccessKey()
            )
        }
        let page = try await wallhavenClient.fetchPage(
            keyword: session.keyword,
            page: session.nextPage,
            purity: session.wallhavenPurity,
            filters: session.filters,
            apiKey: settingsStore.wallhavenAPIKey(),
            minWidth: Self.minimumPixelWidth,
            minHeight: Self.minimumPixelHeight
        )

        let items = page.wallpapers.map { wp in
            WallpaperSearchResult(
                id: wp.normalizedImageURLKey,
                source: .wallhaven,
                imageURL: wp.imageURL,
                thumbnailURL: wp.thumbnailURL,
                pageURL: wp.pageURL,
                width: wp.width,
                height: wp.height,
                title: "Wallhaven \(wp.id)"
            )
        }
        return (items, page.lastPage)
    }

    private func runSelectedDownloads(
        _ items: [WallpaperSearchResult],
        keyword: String,
        targetFolder: URL
    ) async {
        defer {
            isDownloading = false
            progressMessage = nil
            activeTask = nil
        }

        let total = items.count
        var savedCount = 0
        var skippedDuplicateCount = 0
        var failedCount = 0
        var index = 0

        while index < items.count && !Task.isCancelled {
            let batchEnd = min(index + Self.maxConcurrentDownloads, items.count)
            let batch = Array(items[index..<batchEnd])
            index = batchEnd

            progressMessage = "Downloading \(savedCount) of \(total)…"

            let session = self.imageSession
            let outcomes = await withTaskGroup(of: DownloadAttemptOutcome.self) { group in
                for item in batch {
                    group.addTask {
                        let validated = await Self.fetchAndValidateImage(for: item, session: session)
                        return DownloadAttemptOutcome(result: item, image: validated)
                    }
                }
                var collected: [DownloadAttemptOutcome] = []
                collected.reserveCapacity(batch.count)
                for await outcome in group {
                    collected.append(outcome)
                }
                return collected
            }

            if Task.isCancelled { break }

            let outcomeByID = Dictionary(uniqueKeysWithValues: outcomes.map { ($0.result.id, $0) })

            for item in batch {
                guard let outcome = outcomeByID[item.id] else { continue }
                guard let validated = outcome.image else {
                    failedCount += 1
                    continue
                }

                if historyStore.hasDownloadedURL(item.id) || historyStore.hasDownloadedHash(validated.contentSHA256) {
                    historyStore.recordDownload(normalizedURL: item.id, sha256Hex: validated.contentSHA256)
                    skippedDuplicateCount += 1
                    selectedResultIDs.remove(item.id)
                    savedResultIDs.insert(item.id)
                    continue
                }

                do {
                    if item.source == .unsplash {
                        try await unsplashClient.trackDownload(item, key: settingsStore.unsplashAccessKey())
                        try Task.checkCancellation()
                    }
                    _ = try saveWallpaperFile(validated, keyword: keyword, in: targetFolder)
                    historyStore.recordDownload(normalizedURL: item.id, sha256Hex: validated.contentSHA256)
                    selectedResultIDs.remove(item.id)
                    savedResultIDs.insert(item.id)
                    savedCount += 1
                    progressMessage = "Downloading \(savedCount) of \(total)…"
                    library.reloadWallpapers()
                } catch is CancellationError {
                    break
                } catch let error as UnsplashError {
                    errorMessage = "Saved \(savedCount) of \(total). \(error.localizedDescription)"
                    return
                } catch {
                    errorMessage = "Could not save wallpaper: \(error.localizedDescription)"
                    return
                }
            }
        }

        if Task.isCancelled {
            let word = savedCount == 1 ? "wallpaper" : "wallpapers"
            statusMessage = savedCount > 0
                ? "Download stopped. Saved \(savedCount) \(word)."
                : "Download stopped."
            return
        }

        let folderName = targetFolder.lastPathComponent.isEmpty ? targetFolder.path : targetFolder.lastPathComponent
        let savedWord = savedCount == 1 ? "wallpaper" : "wallpapers"

        if savedCount > 0 && failedCount == 0 && skippedDuplicateCount == 0 {
            statusMessage = "Saved \(savedCount) \(savedWord) to \(folderName)."
            errorMessage = nil
        } else if savedCount > 0 {
            var notes: [String] = []
            if skippedDuplicateCount > 0 {
                notes.append("\(skippedDuplicateCount) already saved")
            }
            if failedCount > 0 {
                notes.append("\(failedCount) unavailable or under 4K")
            }
            statusMessage = "Saved \(savedCount) \(savedWord) to \(folderName) (\(notes.joined(separator: ", ")))."
            errorMessage = nil
        } else if skippedDuplicateCount > 0 && failedCount == 0 {
            statusMessage = "Selected wallpapers were already downloaded."
            errorMessage = nil
        } else {
            statusMessage = nil
            errorMessage = "Could not download the selected images (source host unavailable or image was below 3840×2160 landscape)."
        }
    }

    private func saveWallpaperFile(
        _ image: ValidatedWallpaperImage,
        keyword: String,
        in folderURL: URL
    ) throws -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: folderURL.path) {
            try fm.createDirectory(at: folderURL, withIntermediateDirectories: true)
        }

        let slug = Self.filenameSlug(for: keyword)
        let hashPrefix = String(image.contentSHA256.prefix(8))
        var destinationURL = folderURL.appendingPathComponent("\(slug)-\(hashPrefix).\(image.fileExtension)")
        var suffix = 2
        while fm.fileExists(atPath: destinationURL.path) {
            destinationURL = folderURL.appendingPathComponent("\(slug)-\(hashPrefix)-\(suffix).\(image.fileExtension)")
            suffix += 1
        }

        // Stage the file beside its destination so the watcher only sees finished files.
        let staging = folderURL.appendingPathComponent(".\(UUID().uuidString).part")
        try image.fileData.write(to: staging, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: staging) }
        try image.result.credit?.attach(to: staging)
        try fm.moveItem(at: staging, to: destinationURL)
        return destinationURL
    }

    // MARK: - Candidate Fetch & 4K Landscape Validation

    private nonisolated static func fetchAndValidateImage(
        for result: WallpaperSearchResult,
        session: URLSession
    ) async -> ValidatedWallpaperImage? {
        if Task.isCancelled { return nil }

        var request = URLRequest(url: result.imageURL)
        request.httpMethod = "GET"
        request.setValue(imageUserAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/apng,image/*,*/*;q=0.8", forHTTPHeaderField: "Accept")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            return nil
        }

        guard !Task.isCancelled else { return nil }
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            return nil
        }

        guard data.count >= minDownloadBytes, data.count <= maxDownloadBytes else {
            return nil
        }

        return validateAndPrepareImage(data: data, result: result)
    }

    private nonisolated static func validateAndPrepareImage(
        data: Data,
        result: WallpaperSearchResult
    ) -> ValidatedWallpaperImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }

        guard CGImageSourceGetCount(source) == 1 else {
            return nil
        }

        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int,
              let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int,
              rawWidth > 0, rawHeight > 0 else {
            return nil
        }

        let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
        let isRotated90 = (5...8).contains(orientation)
        let pixelWidth = isRotated90 ? rawHeight : rawWidth
        let pixelHeight = isRotated90 ? rawWidth : rawHeight

        guard pixelWidth > pixelHeight,
              pixelWidth >= minimumPixelWidth,
              pixelHeight >= minimumPixelHeight else {
            return nil
        }

        let verifyOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard CGImageSourceCreateThumbnailAtIndex(source, 0, verifyOptions as CFDictionary) != nil else {
            return nil
        }

        let sourceType = CGImageSourceGetType(source) as String?
        let preparedData: Data
        let fileExtension: String

        if sourceType == UTType.jpeg.identifier {
            preparedData = data
            fileExtension = "jpg"
        } else if sourceType == UTType.png.identifier {
            preparedData = data
            fileExtension = "png"
        } else if sourceType == UTType.heic.identifier {
            preparedData = data
            fileExtension = "heic"
        } else {
            guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let jpegData = encodeJPEG(cgImage: cgImage, quality: 0.92) else {
                return nil
            }
            preparedData = jpegData
            fileExtension = "jpg"
        }

        let digest = SHA256.hash(data: data)
        let sha256Hex = digest.map { String(format: "%02x", $0) }.joined()

        return ValidatedWallpaperImage(
            result: result,
            fileData: preparedData,
            fileExtension: fileExtension,
            contentSHA256: sha256Hex,
            width: pixelWidth,
            height: pixelHeight
        )
    }

    private nonisolated static func encodeJPEG(cgImage: CGImage, quality: Double) -> Data? {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return output as Data
    }

    private nonisolated static func filenameSlug(for keyword: String) -> String {
        let lower = keyword.lowercased()
        var parts: [String] = []
        var current = ""

        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                parts.append(current)
                current = ""
            }
        }
        if !current.isEmpty {
            parts.append(current)
        }

        let joined = parts.joined(separator: "-")
        if joined.isEmpty {
            return "wallpaper"
        }
        return String(joined.prefix(36))
    }
}
