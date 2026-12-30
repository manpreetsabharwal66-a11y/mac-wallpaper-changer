// WallhavenClient.swift
//
// Isolated Wallhaven API v1 client (https://wallhaven.cc/help/api).
// All Wallhaven-specific query parameters and JSON response decoding live here.

import Foundation

enum WallhavenCategory: String, Codable, CaseIterable, Sendable {
    case general, anime, people
}

enum WallhavenSort: String, Codable, CaseIterable, Sendable {
    case relevance, favorites
}

struct WallhavenFilters: Codable, Equatable, Sendable {
    var categories = Set(WallhavenCategory.allCases)
    var sorting: WallhavenSort = .relevance

    var bitmask: String {
        WallhavenCategory.allCases.map { categories.contains($0) ? "1" : "0" }.joined()
    }
}

enum WallhavenPurity: String, CaseIterable, Codable, Identifiable, Sendable {
    case safe
    case sketchy
    case nsfw

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .safe:
            return "Safe"
        case .sketchy:
            return "Sketchy"
        case .nsfw:
            return "NSFW"
        }
    }

    /// Wallhaven API `purity` bitmask: [sfw][sketchy][nsfw].
    /// `100` (SFW) and `110` (SFW + Sketchy) work publicly; `111` (includes NSFW) requires a valid API key.
    var apiBitmask: String {
        switch self {
        case .safe:
            return "100"
        case .sketchy:
            return "110"
        case .nsfw:
            return "111"
        }
    }

    var requiresAPIKey: Bool {
        self == .nsfw
    }

    static func availableLevels(hasAPIKey: Bool) -> [WallhavenPurity] {
        hasAPIKey ? [.safe, .sketchy, .nsfw] : [.safe, .sketchy]
    }
}

struct WallhavenWallpaper: Sendable, Hashable {
    let id: String
    let pageURL: URL
    let imageURL: URL
    let thumbnailURL: URL
    let width: Int
    let height: Int
    let purity: String

    var normalizedImageURLKey: String {
        // Preserve the URL keys already stored in download history.
        guard var parts = URLComponents(url: imageURL, resolvingAgainstBaseURL: false) else {
            return imageURL.absoluteString
        }
        parts.scheme = parts.scheme?.lowercased()
        parts.host = parts.host?.lowercased()
        parts.fragment = nil
        return parts.string ?? imageURL.absoluteString
    }
}

struct WallhavenSearchPage: Sendable {
    let wallpapers: [WallhavenWallpaper]
    let currentPage: Int
    let lastPage: Int
    let total: Int
}

enum WallhavenError: LocalizedError, Sendable {
    case invalidKeyword
    case missingAPIKey
    case invalidAPIKey
    case timedOut
    case networkUnreachable(String)
    case rateLimited
    case httpError(Int)
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .invalidKeyword:
            return "Enter one or more keywords to search."
        case .missingAPIKey:
            return "NSFW search requires a Wallhaven API key. Paste and save your key in Wallhaven settings."
        case .invalidAPIKey:
            return "Your Wallhaven API key was rejected (HTTP 401). Please check your key and save it again."
        case .timedOut:
            return "Wallhaven stopped responding (request timed out). Please try again."
        case .networkUnreachable:
            return "Could not reach Wallhaven. Check your internet connection and try again."
        case .rateLimited:
            return "Wallhaven rate limit reached (HTTP 429). Please wait a minute and try again."
        case .httpError(let statusCode):
            return "Wallhaven stopped responding (HTTP \(statusCode)). Please try again later."
        case .unexpectedResponse:
            return "Wallhaven returned an unexpected response and could not be read. Please try again later."
        }
    }
}

private struct WallhavenAPIResponse: Decodable {
    let data: [WallhavenAPIItem]
    let meta: WallhavenAPIMeta
}

private struct WallhavenAPIItem: Decodable {
    let id: String
    let url: String
    let path: String
    let purity: String
    let dimensionX: Int
    let dimensionY: Int
    let thumbs: WallhavenAPIThumbs

    enum CodingKeys: String, CodingKey {
        case id
        case url
        case path
        case purity
        case dimensionX = "dimension_x"
        case dimensionY = "dimension_y"
        case thumbs
    }
}

private struct WallhavenAPIThumbs: Decodable {
    let large: String?
    let original: String?
    let small: String?
}

private struct WallhavenAPIMeta: Decodable {
    let currentPage: Int
    let lastPage: Int
    let total: Int

    enum CodingKeys: String, CodingKey {
        case currentPage = "current_page"
        case lastPage = "last_page"
        case total
    }
}

struct WallhavenClient: Sendable {
    private static let endpointURL = "https://wallhaven.cc/api/v1/search"
    private static let userAgent = "MacWallpaperChanger/1.0 (macOS)"

    private let session: URLSession

    init(timeoutInterval: TimeInterval = 15, configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = max(timeoutInterval * 2, 25)
        self.session = URLSession(configuration: config)
    }

    func buildSearchURL(
        keyword: String,
        page: Int,
        purity: WallhavenPurity = .safe,
        filters: WallhavenFilters = WallhavenFilters(),
        minWidth: Int = 3840,
        minHeight: Int = 2160
    ) -> URL? {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard var components = URLComponents(string: Self.endpointURL) else {
            return nil
        }

        components.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "categories", value: filters.bitmask),
            URLQueryItem(name: "purity", value: purity.apiBitmask),
            URLQueryItem(name: "sorting", value: filters.sorting.rawValue),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "atleast", value: "\(minWidth)x\(minHeight)"),
            URLQueryItem(name: "ratios", value: "landscape"),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        return components.url
    }

    func fetchPage(
        keyword: String,
        page: Int,
        purity: WallhavenPurity = .safe,
        filters: WallhavenFilters = WallhavenFilters(),
        apiKey: String? = nil,
        minWidth: Int = 3840,
        minHeight: Int = 2160
    ) async throws -> WallhavenSearchPage {
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasKey = !(trimmedKey?.isEmpty ?? true)

        if purity.requiresAPIKey && !hasKey {
            throw WallhavenError.missingAPIKey
        }

        guard let url = buildSearchURL(
            keyword: keyword,
            page: page,
            purity: purity,
            filters: filters,
            minWidth: minWidth,
            minHeight: minHeight
        ) else {
            throw WallhavenError.invalidKeyword
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let trimmedKey, !trimmedKey.isEmpty {
            // Send the API key in the HTTP header rather than in the URL query string.
            request.setValue(trimmedKey, forHTTPHeaderField: "X-API-Key")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch is CancellationError {
            throw CancellationError()
        } catch let urlError as URLError {
            if urlError.code == .cancelled {
                throw CancellationError()
            }
            if urlError.code == .timedOut {
                throw WallhavenError.timedOut
            }
            throw WallhavenError.networkUnreachable(urlError.localizedDescription)
        } catch {
            throw WallhavenError.networkUnreachable(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw WallhavenError.unexpectedResponse
        }
        if httpResponse.statusCode == 401 {
            throw WallhavenError.invalidAPIKey
        }
        if httpResponse.statusCode == 429 {
            throw WallhavenError.rateLimited
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw WallhavenError.httpError(httpResponse.statusCode)
        }

        let decoded: WallhavenAPIResponse
        do {
            decoded = try JSONDecoder().decode(WallhavenAPIResponse.self, from: data)
        } catch {
            throw WallhavenError.unexpectedResponse
        }

        var results: [WallhavenWallpaper] = []
        results.reserveCapacity(decoded.data.count)

        for item in decoded.data {
            // Enforce landscape and minimum resolution locally as well.
            guard item.dimensionX > item.dimensionY,
                  item.dimensionX >= minWidth,
                  item.dimensionY >= minHeight else {
                continue
            }

            guard let pageURL = URL(string: item.url),
                  let imageURL = URL(string: item.path) else {
                continue
            }

            let thumbString = item.thumbs.small ?? item.thumbs.large ?? item.thumbs.original ?? item.path
            guard let thumbnailURL = URL(string: thumbString) else {
                continue
            }

            results.append(
                WallhavenWallpaper(
                    id: item.id,
                    pageURL: pageURL,
                    imageURL: imageURL,
                    thumbnailURL: thumbnailURL,
                    width: item.dimensionX,
                    height: item.dimensionY,
                    purity: item.purity
                )
            )
        }

        return WallhavenSearchPage(
            wallpapers: results,
            currentPage: decoded.meta.currentPage,
            lastPage: decoded.meta.lastPage,
            total: decoded.meta.total
        )
    }
}
