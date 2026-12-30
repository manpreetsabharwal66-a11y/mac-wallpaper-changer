import Foundation

enum UnsplashError: LocalizedError, Equatable {
    case missingKey, invalidKey, rateLimit, invalidResponse, unavailable

    var errorDescription: String? {
        switch self {
        case .missingKey: return "Enter and save your Unsplash Access Key in the Download panel before searching or downloading."
        case .invalidKey: return "Unsplash Access Key is invalid or lacks permission. Check the Access Key and save it again."
        case .rateLimit: return "Unsplash’s API limit was reached. Try again after the hourly reset."
        case .invalidResponse: return "Unsplash returned an unexpected response. Try again later."
        case .unavailable: return "Could not reach Unsplash. Check your connection and try again."
        }
    }
}

struct PhotoCredit: Codable, Hashable, Sendable {
    let name: String
    let profile: URL
    let page: URL

    // Keep public credit links with the downloaded file, including across Finder renames.
    private static let attribute = "com.local.mac-wallpaper-changer.credit"

    func attach(to file: URL) throws {
        let data = try JSONEncoder().encode(self)
        let status = data.withUnsafeBytes {
            setxattr(file.path, Self.attribute, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        if status != 0 { throw CocoaError(.fileWriteUnknown) }
    }

    static func read(from file: URL) -> Self? {
        let size = getxattr(file.path, attribute, nil, 0, 0, XATTR_NOFOLLOW)
        guard (1...16384).contains(size) else { return nil }
        var data = Data(count: size)
        let count = data.withUnsafeMutableBytes {
            getxattr(file.path, attribute, $0.baseAddress, size, 0, XATTR_NOFOLLOW)
        }
        guard count == size, let value = try? JSONDecoder().decode(Self.self, from: data),
              UnsplashClient.isHTTPS(value.profile, host: "unsplash.com"),
              UnsplashClient.isHTTPS(value.page, host: "unsplash.com") else { return nil }
        return value
    }
}

private struct UnsplashPage: Decodable {
    struct Photo: Decodable {
        struct Images: Decodable { let full, small: URL }
        struct Links: Decodable { let html, download_location: URL }
        struct Photographer: Decodable {
            struct Profile: Decodable { let html: URL }
            let name: String
            let links: Profile
        }
        let id: String
        let width, height: Int
        let alt_description: String?
        let urls: Images
        let links: Links
        let user: Photographer
    }
    let total_pages: Int
    let results: [Photo]
}

// Never forward a credential on redirects, including from a tracking endpoint.
private final class NoAPIRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct UnsplashClient: Sendable {
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        session = URLSession(configuration: configuration, delegate: NoAPIRedirects(), delegateQueue: nil)
    }

    static func checkedKey(_ input: String?) throws -> String {
        let key = input?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !key.isEmpty else { throw UnsplashError.missingKey }
        guard key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw UnsplashError.invalidKey }
        return key
    }

    static func isHTTPS(_ url: URL, host: String) -> Bool {
        url.scheme == "https" && url.host == host && url.user == nil && url.password == nil && url.port == nil
    }

    private static func referral(_ url: URL) -> URL? {
        guard isHTTPS(url, host: "unsplash.com"),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var items = (parts.queryItems ?? []).filter { !["utm_source", "utm_medium"].contains($0.name) }
        items.append(URLQueryItem(name: "utm_source", value: "mac_wallpaper_changer"))
        items.append(URLQueryItem(name: "utm_medium", value: "referral"))
        parts.queryItems = items
        return parts.url
    }

    private func request(_ url: URL, key: String?) async throws -> Data {
        guard Self.isHTTPS(url, host: "api.unsplash.com") else { throw UnsplashError.invalidResponse }
        var request = URLRequest(url: url)
        request.setValue("Client-ID \(try Self.checkedKey(key))", forHTTPHeaderField: "Authorization")
        request.setValue("v1", forHTTPHeaderField: "Accept-Version")
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw UnsplashError.invalidResponse }
            switch http.statusCode {
            case 200...299: return data
            case 403 where http.value(forHTTPHeaderField: "X-Ratelimit-Remaining") == "0", 429:
                throw UnsplashError.rateLimit
            case 401, 403: throw UnsplashError.invalidKey
            default: throw UnsplashError.unavailable
            }
        } catch let error as UnsplashError {
            throw error
        } catch {
            try Task.checkCancellation()
            throw UnsplashError.unavailable
        }
    }

    func fetchPage(keyword: String, page: Int, key: String?) async throws -> (items: [WallpaperSearchResult], lastPage: Int) {
        var parts = URLComponents(string: "https://api.unsplash.com/search/photos")!
        parts.queryItems = [
            URLQueryItem(name: "query", value: keyword),
            URLQueryItem(name: "orientation", value: "landscape"),
            URLQueryItem(name: "order_by", value: "relevant"),
            URLQueryItem(name: "per_page", value: "30"),
            URLQueryItem(name: "page", value: String(page))
        ]
        guard let url = parts.url else { throw UnsplashError.invalidResponse }
        let data = try await request(url, key: key)
        guard let response = try? JSONDecoder().decode(UnsplashPage.self, from: data) else {
            throw UnsplashError.invalidResponse
        }
        let items = response.results.compactMap { photo -> WallpaperSearchResult? in
            guard !photo.id.isEmpty, photo.width > photo.height,
                  photo.width >= WallpaperDownloader.minimumPixelWidth,
                  photo.height >= WallpaperDownloader.minimumPixelHeight,
                  Self.isHTTPS(photo.urls.full, host: "images.unsplash.com"),
                  Self.isHTTPS(photo.urls.small, host: "images.unsplash.com"),
                  Self.isHTTPS(photo.links.download_location, host: "api.unsplash.com"),
                  let page = Self.referral(photo.links.html),
                  let profile = Self.referral(photo.user.links.html) else { return nil }
            return WallpaperSearchResult(
                id: "unsplash:" + photo.id, source: .unsplash,
                imageURL: photo.urls.full, thumbnailURL: photo.urls.small,
                pageURL: page, width: photo.width, height: photo.height,
                title: photo.alt_description, credit: PhotoCredit(name: photo.user.name, profile: profile, page: page),
                downloadLocation: photo.links.download_location
            )
        }
        return (items, response.total_pages)
    }

    func trackDownload(_ result: WallpaperSearchResult, key: String?) async throws {
        guard let endpoint = result.downloadLocation, endpoint.path.hasPrefix("/photos/"),
              endpoint.path.hasSuffix("/download") else { throw UnsplashError.invalidResponse }
        _ = try await request(endpoint, key: key)
    }
}
