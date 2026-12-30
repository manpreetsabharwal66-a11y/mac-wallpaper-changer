import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func check(_ condition: Bool, _ description: String) throws {
    guard condition else { throw Failure(description) }
    print("PASS  \(description)")
}

@MainActor
private func waitFor(_ description: String, _ condition: () -> Bool) async throws {
    for _ in 0..<160 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
    throw Failure("Timed out waiting for \(description)")
}

private func jpeg(_ width: Int, _ height: Int) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(gray: 0.4, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let buffer = NSMutableData()
    let dest = CGImageDestinationCreateWithData(buffer, UTType.jpeg.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, context.makeImage()!, nil)
    precondition(CGImageDestinationFinalize(dest))
    return buffer as Data
}

// Offline, deterministic responses. No live keys or external requests.
private final class Fixture: URLProtocol {
    static let token = UUID().uuidString
    static let full = jpeg(3840, 2160)
    static let small = jpeg(1920, 1080)
    static var tracked = 0
    static var rejectTracking = false
    static var undersized = false

    static var configuration: URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Fixture.self]
        return config
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let params = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems ?? []
        func value(_ key: String) -> String? { params.first { $0.name == key }?.value }
        let page = Int(value("page") ?? "1")!
        var code = 200
        var data = Data()
        let header = request.value(forHTTPHeaderField: "Authorization")
        precondition(!url.absoluteString.contains(Self.token))
        switch url.host {
        case "api.unsplash.com":
            if header != "Client-ID " + Self.token {
                code = 401
            } else if url.path == "/search/photos" {
                precondition(value("orientation") == "landscape" && value("order_by") == "relevant")
                if value("query") == "limited" { code = 429 }
                let photos: [[String: Any]] = (0...24).map { i in
                    let id = String((page - 1) * 20 + i)
                    return ["id": id, "width": i == 0 ? 3839 : 3840, "height": i == 1 ? 4000 : 2160,
                            "urls": ["full": "https://images.unsplash.com/full-\(id)?ixid=fixture",
                                     "small": "https://images.unsplash.com/small-\(id)"],
                            "links": ["html": "https://unsplash.com/photos/\(id)",
                                      "download_location": "https://api.unsplash.com/photos/\(id)/download?ixid=fixture"],
                            "user": ["name": "Photographer", "links": ["html": "https://unsplash.com/@photographer"]]]
                }
                data = try! JSONSerialization.data(withJSONObject: ["total_pages": 2, "results": photos + [photos[2]]])
            } else {
                precondition(url.path.hasSuffix("/download") && value("ixid") == "fixture")
                Self.tracked += 1
                if Self.rejectTracking { code = 401 }
            }
        case "images.unsplash.com":
            precondition(header == nil && url.path.hasPrefix("/full-") && value("ixid") == "fixture")
            data = Self.undersized ? Self.small : Self.full
        case "wallhaven.cc":
            precondition(header == nil)
            let images: [[String: Any]] = (1...24).map { i in
                let id = String((page - 1) * 22 + i)
                return ["id": id, "url": "https://wallhaven.cc/w/\(id)", "path": "https://w.wallhaven.cc/\(id).jpg",
                        "dimension_x": 3840, "dimension_y": 2160, "purity": "sfw",
                        "thumbs": ["small": "https://th.wallhaven.cc/\(id).jpg"]]
            }
            let meta = ["current_page": page, "last_page": 2, "total": 46]
            data = try! JSONSerialization.data(withJSONObject: ["data": images, "meta": meta])
        default: preconditionFailure("Unexpected request")
        }
        let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main
@MainActor
private enum Tests {
    static func main() async {
        do {
            try await run()
            print("All checks passed")
        } catch {
            print("FAIL  \(error)")
            exit(1)
        }
    }

    static func run() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let folder = root.appendingPathComponent("pictures", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let settingsFile = root.appendingPathComponent("testSettings.json")
        let historyFile = root.appendingPathComponent("testHistory.json")
        let service = "test.mac-wallpaper-changer.\(UUID().uuidString)"
        let key = KeychainStore(service: service, account: KeychainStore.unsplashAccount)
        let other = KeychainStore(service: service)
        defer { try? key.delete() }
        var initial = AppSettings.makeDefault()
        initial.folderPath = folder.path
        try JSONEncoder().encode(initial).write(to: settingsFile)
        let settings = SettingsStore(settingsFileURL: settingsFile, wallhavenKeychain: other,
                                     unsplashKeychain: key, syncLoginItem: false)
        let library = WallpaperLibrary(settingsStore: settings)
        let unsplash = UnsplashClient(configuration: Fixture.configuration)
        let wallhaven = WallhavenClient(configuration: Fixture.configuration)
        func downloader() -> WallpaperDownloader {
            WallpaperDownloader(settingsStore: settings, library: library, wallhavenClient: wallhaven,
                                unsplashClient: unsplash, historyStore: DownloadHistoryStore(fileURL: historyFile),
                                imageConfiguration: Fixture.configuration)
        }
        let legacy = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"wallpaperSource":"bing","shuffle":true}"#.utf8))
        try check(legacy.wallpaperSource == .wallhaven && legacy.shuffle, "Retired source falls back without losing preferences")
        let filters = WallhavenFilters(categories: [.general, .people], sorting: .favorites)
        settings.setWallhavenFilters(filters)
        let url = wallhaven.buildSearchURL(keyword: "lake", page: 2, purity: .sketchy, filters: filters)!
        try check(["categories=101", "sorting=favorites", "purity=110", "page=2", "atleast=3840x2160"].allSatisfy {
            url.absoluteString.contains($0)
        }, "Wallhaven filter, sort, page, purity and minimum size")
        try check(try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: settingsFile)).wallhavenFilters == filters,
                  "Wallhaven filters persist")
        try check(WallhavenFilters(categories: [.anime]).bitmask == "010", "Anime bitmask")
        settings.setWallhavenFilters(WallhavenFilters())
        settings.setWallpaperSource(.unsplash)
        let search = downloader()
        search.searchQuery = "lake"
        search.startSearch()
        try check(search.errorMessage == UnsplashError.missingKey.errorDescription, "Missing key message")
        try check(!settings.saveUnsplashKey("invalid\nheader"), "Malformed key rejected")
        try check(settings.saveUnsplashKey(Fixture.token) && key.loadString() == Fixture.token && other.loadString() == nil,
                  "Separate macOS Keychain item")
        do {
            _ = try await unsplash.fetchPage(keyword: "lake", page: 1, key: UUID().uuidString)
            throw Failure("Invalid key accepted")
        } catch UnsplashError.invalidKey { print("PASS  Invalid key response") }
        do {
            _ = try await unsplash.fetchPage(keyword: "limited", page: 1, key: Fixture.token)
            throw Failure("Rate limit ignored")
        } catch UnsplashError.rateLimit { print("PASS  Rate limit message") }

        for source in [WallpaperSource.unsplash, .wallhaven] {
            settings.setWallpaperSource(source)
            let first = downloader()
            first.searchQuery = "Mountain   Lake"
            first.startSearch()
            try await waitFor("first page") { !first.isSearching }
            let ids = Set(first.searchResults.map(\.id))
            try check(ids.count == 10 && first.searchResults.allSatisfy { $0.width >= 3840 && $0.height >= 2160 && $0.width > $0.height },
                      "\(source) ten unique 4K landscapes")
            first.loadMoreResults()
            try await waitFor("more") { !first.isSearching }
            let more = Set(first.searchResults.map(\.id))
            try check(more.count == 20 && ids.isSubset(of: more), "\(source) Show 10 More")
            first.refreshResults()
            try await waitFor("refresh") { !first.isSearching }
            let next = Set(first.searchResults.map(\.id))
            try check(next.count == 10 && next.isDisjoint(with: more), "\(source) Refresh across overlapping pages")
            let restarted = downloader()
            restarted.searchQuery = " mountain lake "
            restarted.startSearch()
            try await waitFor("repeat search") { !restarted.isSearching }
            let repeated = Set(restarted.searchResults.map(\.id))
            try check(repeated.count == 10 && repeated.isDisjoint(with: more.union(next)), "\(source) persistent history and normalized keywords")
            restarted.loadMoreResults()
            try await waitFor("remaining matches") { !restarted.isSearching }
            let exhausted = Set(restarted.searchResults.map(\.id))
            try check(!restarted.canLoadMore && exhausted.count == restarted.searchResults.count &&
                      exhausted.isDisjoint(with: more.union(next)), "\(source) exhausts eligible results without repeats")
            restarted.refreshResults()
            try await waitFor("new cycle") { !restarted.isSearching }
            try check(restarted.searchResults.count == 10 && restarted.statusMessage?.contains("previously seen") == true,
                      "\(source) explains when results must be reused")
        }
        settings.setWallpaperSource(.unsplash)
        let downloads = downloader()
        downloads.searchQuery = "lake"
        downloads.startSearch()
        try await waitFor("download candidates") { !downloads.isSearching }
        let photo = downloads.searchResults[0]
        try check(photo.credit?.profile.absoluteString.contains("utm_medium=referral") == true &&
                  photo.pageURL.absoluteString.contains("utm_source=mac_wallpaper_changer"), "Linked photographer and photo credits")
        let image = await downloads.loadLargePreviewImage(for: photo)
        try check(image?.size.width == 3840 && Fixture.tracked == 0, "Full remote preview without download tracking")
        downloads.toggleSelection(for: photo)
        Fixture.undersized = true
        downloads.downloadSelected()
        try await waitFor("small image rejection") { !downloads.isBusy }
        try check(Fixture.tracked == 0 && library.wallpapers.isEmpty && downloads.errorMessage != nil, "Reject false 4K metadata before tracking")
        Fixture.undersized = false
        Fixture.rejectTracking = true
        downloads.downloadSelected()
        try await waitFor("tracker failure") { !downloads.isBusy }
        try check(Fixture.tracked == 1 && library.wallpapers.isEmpty && downloads.errorMessage?.contains("Access Key") == true,
                  "Failed tracking prevents save and preserves selection")
        Fixture.rejectTracking = false
        downloads.downloadSelected()
        try await waitFor("download") { !downloads.isBusy && library.wallpapers.count == 1 }
        let item = library.wallpapers[0]
        try check(Fixture.tracked == 2 && item.credit == photo.credit && downloads.isSaved(photo), "Selected download, tracking and local credit")
        try check(DownloadHistoryStore(fileURL: historyFile).hasDownloadedURL(photo.id), "Stable downloaded photo ID persists")
        let otherQuery = downloader()
        otherQuery.searchQuery = "water"
        otherQuery.startSearch()
        try await waitFor("different keyword") { !otherQuery.isBusy }
        while otherQuery.canLoadMore {
            otherQuery.loadMoreResults()
            try await waitFor("all eligible photos") { !otherQuery.isBusy }
        }
        try check(otherQuery.searchResults.count == 42 && !otherQuery.searchResults.contains { $0.id == photo.id },
                  "Downloaded photos stay excluded across keywords")
        settings.setWallpaperSource(.wallhaven)
        settings.setWallhavenFilters(filters)
        let ranked = downloader()
        ranked.searchQuery = "mountain lake"
        ranked.startSearch()
        try await waitFor("favorites") { !ranked.isBusy }
        try check(ranked.searchResults.map(\.id) == (1...10).map { "https://w.wallhaven.cc/\($0).jpg" },
                  "Favorites preserves server ranking and has independent history")
        settings.setWallpaperSource(.unsplash)
        let local = await FullResolutionImage.load(item.url)
        try check(local?.size == NSSize(width: 3840, height: 2160), "Local preview keeps all pixels")
        try check(try [settingsFile, historyFile].allSatisfy { try !String(contentsOf: $0, encoding: .utf8).contains(Fixture.token) },
                  "No key in settings or history")
        let added = folder.appendingPathComponent("added.jpg")
        try Fixture.small.write(to: added)
        try await waitFor("Finder add") { library.wallpapers.count == 2 }
        let renamed = folder.appendingPathComponent("renamed.jpg")
        try fm.moveItem(at: added, to: renamed)
        try await waitFor("Finder rename") { library.item(forPath: renamed.path) != nil }
        let stale = library.item(forPath: renamed.path)!
        try Fixture.full.write(to: renamed, options: .atomic)
        do {
            try library.moveToTrash(stale)
            throw Failure("Replaced file was trashed")
        } catch is CocoaError { print("PASS  Stale confirmation refused") }
        try fm.removeItem(at: renamed)
        try await waitFor("Finder removal") { library.wallpapers.count == 1 }
        print("PASS  Automatic add, rename, remove and count")
        settings.toggleFavorite(item.path)
        settings.pinWallpaper(item.path)
        settings.setActiveWallpaper(item.path, forScreenKey: "test")
        library.reloadWallpapers()
        let trash = try library.moveToTrash(item)
        try check(library.wallpapers.isEmpty && settings.favoritePathSet.isEmpty && settings.settings.pinnedWallpaperPath == nil &&
                  settings.settings.activeWallpaperPathsByScreen.isEmpty, "Trash immediately updates grid and references")
        if let trash { try fm.moveItem(at: trash, to: root.appendingPathComponent("recovered.jpg")) }
        let moved = root.appendingPathComponent("detached")
        try fm.moveItem(at: folder, to: moved)
        try await waitFor("missing folder") { library.folderMissing }
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try Fixture.small.write(to: added)
        try await waitFor("restored folder") { !library.folderMissing && library.wallpapers.count == 1 }
        print("PASS  Monitoring resumes after folder replacement")
        settings.clearUnsplashKey()
        try check(key.loadString() == nil && !settings.hasUnsplashKey, "Keychain removal")
    }
}
