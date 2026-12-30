// BingImageCrawler.swift
//
// Isolated Bing Image Search scraper adapted from hellock/icrawler's
// BingImageCrawler (icrawler/builtin/bing.py), licensed under the MIT License.
// See THIRD_PARTY_LICENSES.md for the full license notice.
//
// All Bing-specific request parameters and HTML parsing live in this file so
// they can be updated in one place if Bing changes its web page markup.

import Foundation

struct BingImageCandidate: Sendable, Hashable {
    let imageURL: URL
    let pageURL: URL
    let thumbnailURL: URL?
    let width: Int?
    let height: Int?
    let sourceMD5: String?
    let title: String?

    var normalizedURLKey: String {
        Self.normalizeURLKey(imageURL)
    }

    static func normalizeURLKey(_ url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        components.scheme = components.scheme?.lowercased()
        components.host = components.host?.lowercased()
        components.fragment = nil
        return (components.string ?? url.absoluteString).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum BingSizeFilter: Sendable, Hashable {
    /// Matches icrawler's `>WxH` size filter: `+filterui:imagesize-custom_W_H`.
    case customMinimum(width: Int, height: Int)
    /// Matches icrawler's `extralarge` size filter: `+filterui:imagesize-wallpaper`.
    case extralarge

    var qftToken: String {
        switch self {
        case .customMinimum(let width, let height):
            return "+filterui:imagesize-custom_\(width)_\(height)"
        case .extralarge:
            return "+filterui:imagesize-wallpaper"
        }
    }

    var cacheKey: String {
        switch self {
        case .customMinimum(let width, let height):
            return "custom_\(width)_\(height)"
        case .extralarge:
            return "wallpaper"
        }
    }
}

enum BingCrawlerError: LocalizedError, Sendable {
    case invalidKeyword
    case timedOut
    case networkUnreachable(String)
    case httpError(Int)
    case unexpectedResponse

    var errorDescription: String? {
        switch self {
        case .invalidKeyword:
            return "Enter one or more keywords to search."
        case .timedOut:
            return "Bing stopped responding (request timed out). Please try again."
        case .networkUnreachable:
            return "Could not reach Bing. Check your internet connection and try again."
        case .httpError(let statusCode):
            return "Bing stopped responding (HTTP \(statusCode)). Please try again later."
        case .unexpectedResponse:
            return "Bing returned an unexpected response and could not be read. Bing may be temporarily blocking requests or its page format may have changed."
        }
    }
}

struct BingImageCrawler: Sendable {
    /// Matches icrawler's BingImageCrawler 1000-result paging cap.
    static let maxOffset = 1000
    static let pageSize = 35

    private static let endpointURL = "https://www.bing.com/images/async"
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"

    private let session: URLSession

    init(timeoutInterval: TimeInterval = 15) {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = timeoutInterval
        config.timeoutIntervalForResource = max(timeoutInterval * 2, 25)
        self.session = URLSession(configuration: config)
    }

    /// Mirrors icrawler's `BingFeeder.feed` URL & `qft` filter format, adding Bing's `adlt` safe-search flag.
    func buildSearchURL(
        keyword: String,
        offset: Int,
        count: Int = BingImageCrawler.pageSize,
        sizeFilter: BingSizeFilter = .customMinimum(width: 3840, height: 2160),
        safeSearch: Bool = true
    ) -> URL? {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        guard var components = URLComponents(string: Self.endpointURL) else {
            return nil
        }

        let qftValue = "\(sizeFilter.qftToken)+filterui:aspect-wide"
        components.queryItems = [
            URLQueryItem(name: "q", value: trimmed),
            URLQueryItem(name: "first", value: String(max(1, offset))),
            URLQueryItem(name: "count", value: String(max(1, count))),
            URLQueryItem(name: "qft", value: qftValue),
            URLQueryItem(name: "adlt", value: safeSearch ? "strict" : "off")
        ]
        return components.url
    }

    func fetchPage(
        keyword: String,
        offset: Int,
        count: Int = BingImageCrawler.pageSize,
        sizeFilter: BingSizeFilter = .customMinimum(width: 3840, height: 2160),
        safeSearch: Bool = true
    ) async throws -> [BingImageCandidate] {
        guard let url = buildSearchURL(
            keyword: keyword,
            offset: offset,
            count: count,
            sizeFilter: sizeFilter,
            safeSearch: safeSearch
        ) else {
            throw BingCrawlerError.invalidKeyword
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        // Pair Bing's SRCHHPGUSR safe-search cookie with the `adlt` query parameter.
        request.setValue(safeSearch ? "SRCHHPGUSR=ADLT=STRICT" : "SRCHHPGUSR=ADLT=OFF", forHTTPHeaderField: "Cookie")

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
                throw BingCrawlerError.timedOut
            }
            throw BingCrawlerError.networkUnreachable(urlError.localizedDescription)
        } catch {
            throw BingCrawlerError.networkUnreachable(error.localizedDescription)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw BingCrawlerError.unexpectedResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw BingCrawlerError.httpError(httpResponse.statusCode)
        }

        let html = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let trimmedHTML = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHTML.isEmpty else {
            if offset <= 1 {
                throw BingCrawlerError.unexpectedResponse
            }
            return []
        }

        let lower = trimmedHTML.lowercased()
        if lower.contains("unusual traffic")
            || lower.contains("are you a robot")
            || (lower.contains("captcha") && !lower.contains("imgpt")) {
            throw BingCrawlerError.unexpectedResponse
        }

        let candidates = Self.parseCandidates(fromHTML: trimmedHTML)
        if candidates.isEmpty && offset <= 1 {
            let hasKnownBingContainer = lower.contains("dgcontrol")
                || lower.contains("mmcomponent_images")
                || lower.contains("imgpt")
                || lower.contains("b_no")
                || lower.contains("no_results")
            if !hasKnownBingContainer {
                throw BingCrawlerError.unexpectedResponse
            }
        }

        return candidates
    }

    /// Mirrors icrawler's `BingParser.parse`: extracts `m` metadata attributes from Bing image tiles
    /// (`murl` full image URL, `purl` source page URL, `turl` preview thumbnail URL) and reads pixel
    /// dimensions from each `<li>` tile block when present.
    static func parseCandidates(fromHTML html: String) -> [BingImageCandidate] {
        guard let liRegex = try? NSRegularExpression(pattern: #"<li\b[^>]*>.*?</li>"#, options: [.dotMatchesLineSeparators]),
              let attrRegex = try? NSRegularExpression(pattern: #"\bm="([^"]+)""#, options: []),
              let murlFallbackRegex = try? NSRegularExpression(pattern: #""murl"\s*:\s*"([^"]+)""#, options: []),
              let dimsRegex = try? NSRegularExpression(pattern: #"(\d{3,5})\s*(?:×|x|&times;)\s*(\d{3,5})"#, options: [.caseInsensitive]) else {
            return []
        }

        let nsHTML = html as NSString
        let liMatches = liRegex.matches(in: html, options: [], range: NSRange(location: 0, length: nsHTML.length))

        var candidates: [BingImageCandidate] = []
        var seenURLs = Set<String>()

        func extract(from block: String, includeDims: Bool) {
            let nsBlock = block as NSString
            let attrMatches = attrRegex.matches(in: block, options: [], range: NSRange(location: 0, length: nsBlock.length))
            let dims = includeDims ? parseDimensions(in: block, regex: dimsRegex) : nil

            for match in attrMatches {
                guard match.numberOfRanges > 1 else { continue }
                let rawAttr = nsBlock.substring(with: match.range(at: 1))
                let unescaped = decodeHTMLEntities(rawAttr)
                guard unescaped.contains("murl") else { continue }

                var murlString: String?
                var purlString: String?
                var turlString: String?
                var md5String: String?
                var titleString: String?

                if let jsonData = unescaped.data(using: .utf8),
                   let dict = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] {
                    murlString = dict["murl"] as? String
                    purlString = dict["purl"] as? String
                    turlString = dict["turl"] as? String
                    md5String = dict["md5"] as? String
                    titleString = dict["t"] as? String
                } else {
                    let nsUnescaped = unescaped as NSString
                    if let fallbackMatch = murlFallbackRegex.firstMatch(
                        in: unescaped,
                        options: [],
                        range: NSRange(location: 0, length: nsUnescaped.length)
                    ), fallbackMatch.numberOfRanges > 1 {
                        murlString = nsUnescaped
                            .substring(with: fallbackMatch.range(at: 1))
                            .replacingOccurrences(of: #"\/"#, with: "/")
                    }
                }

                guard let imageURL = parseHTTPURL(murlString) else {
                    continue
                }

                let pageURL = parseHTTPURL(purlString) ?? imageURL
                let thumbnailURL = parseHTTPURL(turlString)

                let candidate = BingImageCandidate(
                    imageURL: imageURL,
                    pageURL: pageURL,
                    thumbnailURL: thumbnailURL,
                    width: dims?.width,
                    height: dims?.height,
                    sourceMD5: md5String,
                    title: titleString
                )

                if seenURLs.insert(candidate.normalizedURLKey).inserted {
                    candidates.append(candidate)
                }
            }
        }

        if !liMatches.isEmpty {
            for liMatch in liMatches {
                let block = nsHTML.substring(with: liMatch.range)
                extract(from: block, includeDims: true)
            }
        }

        // Fallback scan in case Bing serves image tiles outside <li> containers.
        if candidates.isEmpty {
            extract(from: html, includeDims: false)
        }

        return candidates
    }

    private static func parseDimensions(
        in block: String,
        regex: NSRegularExpression
    ) -> (width: Int, height: Int)? {
        let nsBlock = block as NSString
        let matches = regex.matches(in: block, options: [], range: NSRange(location: 0, length: nsBlock.length))
        for match in matches {
            guard match.numberOfRanges > 2 else { continue }
            guard let width = Int(nsBlock.substring(with: match.range(at: 1))),
                  let height = Int(nsBlock.substring(with: match.range(at: 2))),
                  width >= 100, height >= 100 else {
                continue
            }
            return (width, height)
        }
        return nil
    }

    private static func parseHTTPURL(_ raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        let candidateURL: URL?
        if let direct = URL(string: trimmed) {
            candidateURL = direct
        } else if let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) {
            candidateURL = URL(string: encoded)
        } else {
            candidateURL = nil
        }

        guard let url = candidateURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return nil
        }
        return url
    }

    private static func decodeHTMLEntities(_ text: String) -> String {
        var result = text
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#34;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")

        // Decode any remaining numeric HTML entities (e.g. &#x2F; or &#47;).
        guard result.contains("&#"),
              let regex = try? NSRegularExpression(pattern: #"&#(x[0-9A-Fa-f]+|\d+);"#, options: []) else {
            return result
        }

        let nsResult = result as NSString
        let matches = regex.matches(in: result, options: [], range: NSRange(location: 0, length: nsResult.length))
        for match in matches.reversed() {
            guard match.numberOfRanges > 1 else { continue }
            let token = nsResult.substring(with: match.range(at: 1))
            let scalarValue: UInt32?
            if token.hasPrefix("x") || token.hasPrefix("X") {
                scalarValue = UInt32(token.dropFirst(), radix: 16)
            } else {
                scalarValue = UInt32(token, radix: 10)
            }
            if let scalarValue, let scalar = UnicodeScalar(scalarValue),
               let swiftRange = Range(match.range, in: result) {
                result.replaceSubrange(swiftRange, with: String(scalar))
            }
        }

        return result
    }
}
