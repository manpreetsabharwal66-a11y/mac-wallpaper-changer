import Foundation

enum ChangeInterval: String, CaseIterable, Codable, Identifiable {
    case hourly
    case daily

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .hourly:
            return "Every hour"
        case .daily:
            return "Every day"
        }
    }

    var timeInterval: TimeInterval {
        switch self {
        case .hourly:
            return 3600
        case .daily:
            return 86400
        }
    }
}

enum WallpaperSource: String, CaseIterable, Codable, Identifiable, Sendable {
    case wallhaven
    case unsplash

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .wallhaven:
            return "Wallhaven"
        case .unsplash:
            return "Unsplash"
        }
    }
}

struct WallpaperItem: Identifiable, Hashable, Codable {
    let path: String
    let fileName: String
    let modificationDate: Date
    var fileNumber: UInt64? = nil
    var credit: PhotoCredit? = nil

    var id: String { path }

    var url: URL {
        URL(fileURLWithPath: path)
    }
}

struct AppSettings: Codable, Equatable {
    var folderPath: String
    var changeAutomatically: Bool
    var changeInterval: ChangeInterval
    var shuffle: Bool
    var differentPerScreen: Bool
    var favoritesOnly: Bool
    var launchAtLogin: Bool
    var wallpaperSource: WallpaperSource
    var wallhavenPurity: WallhavenPurity
    var wallhavenFilters = WallhavenFilters()
    var favoritePaths: [String]
    var pinnedWallpaperPath: String?
    var activeWallpaperPathsByScreen: [String: String]
    var lastAutoChangeDate: Date?
    var lastSequentialPath: String?

    enum CodingKeys: String, CodingKey {
        case folderPath
        case changeAutomatically
        case changeInterval
        case shuffle
        case differentPerScreen
        case favoritesOnly
        case launchAtLogin
        case wallpaperSource
        case wallhavenPurity
        case wallhavenFilters
        case favoritePaths
        case pinnedWallpaperPath
        case activeWallpaperPathsByScreen
        case lastAutoChangeDate
        case lastSequentialPath
    }

    init(
        folderPath: String,
        changeAutomatically: Bool,
        changeInterval: ChangeInterval,
        shuffle: Bool,
        differentPerScreen: Bool,
        favoritesOnly: Bool,
        launchAtLogin: Bool,
        wallpaperSource: WallpaperSource = .wallhaven,
        wallhavenPurity: WallhavenPurity = .safe,
        favoritePaths: [String],
        pinnedWallpaperPath: String?,
        activeWallpaperPathsByScreen: [String: String],
        lastAutoChangeDate: Date?,
        lastSequentialPath: String?
    ) {
        self.folderPath = folderPath
        self.changeAutomatically = changeAutomatically
        self.changeInterval = changeInterval
        self.shuffle = shuffle
        self.differentPerScreen = differentPerScreen
        self.favoritesOnly = favoritesOnly
        self.launchAtLogin = launchAtLogin
        self.wallpaperSource = wallpaperSource
        self.wallhavenPurity = wallhavenPurity
        self.favoritePaths = favoritePaths
        self.pinnedWallpaperPath = pinnedWallpaperPath
        self.activeWallpaperPathsByScreen = activeWallpaperPathsByScreen
        self.lastAutoChangeDate = lastAutoChangeDate
        self.lastSequentialPath = lastSequentialPath
    }

    init(from decoder: Decoder) throws {
        let defaults = Self.makeDefault()
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.folderPath = try container.decodeIfPresent(String.self, forKey: .folderPath) ?? defaults.folderPath
        self.changeAutomatically = try container.decodeIfPresent(Bool.self, forKey: .changeAutomatically) ?? defaults.changeAutomatically
        self.changeInterval = (try? container.decodeIfPresent(ChangeInterval.self, forKey: .changeInterval)) ?? defaults.changeInterval
        self.shuffle = try container.decodeIfPresent(Bool.self, forKey: .shuffle) ?? defaults.shuffle
        self.differentPerScreen = try container.decodeIfPresent(Bool.self, forKey: .differentPerScreen) ?? defaults.differentPerScreen
        self.favoritesOnly = try container.decodeIfPresent(Bool.self, forKey: .favoritesOnly) ?? defaults.favoritesOnly
        self.launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? defaults.launchAtLogin
        self.wallpaperSource = (try? container.decodeIfPresent(WallpaperSource.self, forKey: .wallpaperSource)) ?? defaults.wallpaperSource
        self.wallhavenPurity = (try? container.decodeIfPresent(WallhavenPurity.self, forKey: .wallhavenPurity)) ?? defaults.wallhavenPurity
        self.wallhavenFilters = (try? container.decode(WallhavenFilters.self, forKey: .wallhavenFilters)) ?? WallhavenFilters()
        if wallhavenFilters.categories.isEmpty { wallhavenFilters.categories = Set(WallhavenCategory.allCases) }
        self.favoritePaths = try container.decodeIfPresent([String].self, forKey: .favoritePaths) ?? defaults.favoritePaths
        self.pinnedWallpaperPath = try container.decodeIfPresent(String.self, forKey: .pinnedWallpaperPath)
        self.activeWallpaperPathsByScreen = try container.decodeIfPresent([String: String].self, forKey: .activeWallpaperPathsByScreen) ?? defaults.activeWallpaperPathsByScreen
        self.lastAutoChangeDate = try container.decodeIfPresent(Date.self, forKey: .lastAutoChangeDate)
        self.lastSequentialPath = try container.decodeIfPresent(String.self, forKey: .lastSequentialPath)
    }

    static func defaultFolderURL() -> URL {
        let picturesURL = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures", isDirectory: true)
        return picturesURL.appendingPathComponent("Mac Wallpapers", isDirectory: true)
    }

    static func makeDefault() -> AppSettings {
        AppSettings(
            folderPath: defaultFolderURL().path,
            changeAutomatically: false,
            changeInterval: .hourly,
            shuffle: false,
            differentPerScreen: false,
            favoritesOnly: false,
            launchAtLogin: false,
            wallpaperSource: .wallhaven,
            wallhavenPurity: .safe,
            favoritePaths: [],
            pinnedWallpaperPath: nil,
            activeWallpaperPathsByScreen: [:],
            lastAutoChangeDate: nil,
            lastSequentialPath: nil
        )
    }
}
