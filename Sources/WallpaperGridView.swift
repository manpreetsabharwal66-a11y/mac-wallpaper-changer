import AppKit
import SwiftUI

enum WallpaperGridFilter: String, CaseIterable, Identifiable {
    case all
    case favorites

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all:
            return "All"
        case .favorites:
            return "Favorites"
        }
    }
}

private extension View {
    func previewClicks(_ open: @escaping () -> Void) -> some View {
        contentShape(Rectangle())
            .onTapGesture(count: 2, perform: open)
            .onTapGesture(count: 1, perform: open)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { open() }
            .help("Double-click for full resolution")
    }
}

private struct SidebarSwitchRow: View {
    let title: String
    let isOn: Binding<Bool>

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(.system(size: 12.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
    }
}

private struct RemoteThumbnailImage: View {
    let url: URL
    let cache: RemoteThumbnailCache

    @ViewState private var image: NSImage?
    @ViewState private var didFail = false

    var body: some View {
        Color(nsColor: .controlBackgroundColor)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else if didFail {
                    Image(systemName: "photo")
                        .font(.system(size: 20))
                        .foregroundStyle(.tertiary)
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .clipped()
            .task(id: url) {
                didFail = false
                if let cached = cache.cachedImage(for: url) {
                    image = cached
                    return
                }
                image = nil
                if let loaded = await cache.loadImage(from: url) {
                    image = loaded
                } else if !Task.isCancelled {
                    didFail = true
                }
            }
    }
}

private struct SearchResultTile: View {
    let result: WallpaperSearchResult
    let thumbnailCache: RemoteThumbnailCache
    let isSelected: Bool
    let isSaved: Bool
    let isDisabled: Bool
    let onOpenPreview: () -> Void
    let onToggleSelection: () -> Void
    let onOpenPage: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var isHovering = false

    private var borderColor: Color {
        if isSaved {
            return Color.green.opacity(0.75)
        }
        if isSelected {
            return Color.accentColor
        }
        if isHovering {
            return colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.24)
        }
        return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.10)
    }

    private var borderWidth: CGFloat {
        (isSelected || isSaved) ? 2.5 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                RemoteThumbnailImage(url: result.thumbnailURL, cache: thumbnailCache)
                    .aspectRatio(16.0 / 10.0, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .previewClicks(onOpenPreview)

                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: borderWidth)
                    .allowsHitTesting(false)

                // Overlay controls: top-left status, top-right independent selection button, bottom-left size pill
                VStack {
                    HStack(alignment: .top, spacing: 6) {
                        if isSaved {
                            StudioBadgePill(text: "Saved", systemImage: "checkmark.circle.fill", tint: .green)
                                .allowsHitTesting(false)
                        }

                        Spacer(minLength: 4)

                        if !isSaved {
                            Button {
                                onToggleSelection()
                            } label: {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(isHovering ? 0.90 : 0.65))
                                    .frame(width: 28, height: 28)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(isDisabled)
                            .help(isSelected ? "Unselect for download" : "Select for download")
                        }
                    }
                    .padding(8)

                    Spacer()

                    HStack {
                        StudioBadgePill(text: result.dimensionsText)
                            .allowsHitTesting(false)
                        Spacer()
                    }
                    .padding(8)
                }
            }
            .shadow(
                color: Color.black.opacity(isHovering ? (colorScheme == .dark ? 0.45 : 0.16) : (colorScheme == .dark ? 0.25 : 0.08)),
                radius: isHovering ? 12 : 6,
                x: 0,
                y: isHovering ? 5 : 2
            )
            .scaleEffect(isHovering && !reduceMotion ? 1.012 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovering)

            if let credit = result.credit {
                PhotoCreditView(credit: credit)
            }
            // Footer with source domain and independent "Open page" link button
            HStack(spacing: 6) {
                Text(result.pageHostDisplay)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                Button {
                    onOpenPage()
                } label: {
                    HStack(spacing: 3) {
                        Text("Open page")
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 10.5))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Open \(result.pageURL.absoluteString) in browser")
            }
            .padding(.horizontal, 2)
        }
        .onHover { hovering in
            isHovering = hovering
        }
    }
}

struct WallpaperGridTile: View {
    let item: WallpaperItem
    let thumbnailCache: ThumbnailCache
    let isFavorite: Bool
    let isCurrent: Bool
    let isKept: Bool
    let onOpenPreview: () -> Void
    let onTrash: () -> Void
    let onToggleFavorite: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var isHovering = false

    private var borderColor: Color {
        if isKept || isCurrent {
            return Color.accentColor
        }
        if isHovering {
            return colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.24)
        }
        return colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.10)
    }

    private var borderWidth: CGFloat {
        (isKept || isCurrent) ? 2.5 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                WallpaperThumbnailImage(
                    item: item,
                    thumbnailCache: thumbnailCache,
                    maxPixelSize: 560,
                    contentMode: .fill
                )
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .previewClicks(onOpenPreview)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                        .allowsHitTesting(false)
                )

                // Top badges: status on left, favorite star on right
                VStack {
                    HStack(alignment: .top, spacing: 6) {
                        if isKept {
                            StudioBadgePill(text: "Kept", systemImage: "pin.fill", tint: .accentColor)
                                .allowsHitTesting(false)
                        } else if isCurrent {
                            StudioBadgePill(text: "Current")
                                .allowsHitTesting(false)
                        }

                        Spacer(minLength: 4)

                        if isFavorite || isHovering {
                            Button {
                                onToggleFavorite()
                            } label: {
                                Image(systemName: isFavorite ? "star.fill" : "star")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(isFavorite ? Color.yellow : Color.primary)
                                    .frame(width: 28, height: 28)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(
                                        Circle()
                                            .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                        }
                    }
                    .padding(8)

                    Spacer()
                }
            }
            .shadow(
                color: Color.black.opacity(isHovering ? (colorScheme == .dark ? 0.45 : 0.16) : (colorScheme == .dark ? 0.25 : 0.08)),
                radius: isHovering ? 12 : 6,
                x: 0,
                y: isHovering ? 5 : 2
            )
            .scaleEffect(isHovering && !reduceMotion ? 1.012 : 1.0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: isHovering)

            HStack(spacing: 6) {
                Text(item.fileName)
                    .font(.caption)
                    .foregroundStyle((isKept || isCurrent) ? .primary : .secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
                Button(action: onTrash) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Move to Trash…")
                .accessibilityLabel("Move to Trash")
            }
            .padding(.horizontal, 2)
            if let credit = item.credit { PhotoCreditView(credit: credit) }
        }
        .contextMenu {
            Button("Preview", action: onOpenPreview)
            Button("Move to Trash…", role: .destructive, action: onTrash)
        }
        .onHover { hovering in
            isHovering = hovering
        }
        .help(item.fileName)
    }
}

struct WallpaperGridView: View {
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var library: WallpaperLibrary
    @ObservedObject var engine: WallpaperEngine
    @ObservedObject var downloader: WallpaperDownloader

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @ViewState private var trashCandidate: WallpaperItem?
    @ViewState private var trashError: String?
    @ViewState private var previewItem: WallpaperItem?
    @ViewState private var previewSearchResult: WallpaperSearchResult?
    @ViewState private var filter: WallpaperGridFilter = .all
    @ViewState private var tileWidth: Double = GalleryGridMetrics.defaultTileWidth
    @ViewState private var apiKeyInput: String = ""
    @ViewState private var isEditingAPIKey: Bool = false

    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth + 70), spacing: 18)]
    }

    private var displayedWallpapers: [WallpaperItem] {
        switch filter {
        case .all:
            return library.wallpapers
        case .favorites:
            return library.favoriteWallpapers
        }
    }

    private var folderDisplayName: String {
        let url = library.currentFolderURL
        let name = url.lastPathComponent
        return name.isEmpty ? url.path : name
    }

    private var activeWallpaperItem: WallpaperItem? {
        guard let path = engine.primaryActiveWallpaperPath else { return nil }
        return library.item(forPath: path)
    }

    private var currentWallpaperName: String {
        guard let path = engine.primaryActiveWallpaperPath else {
            return "No wallpaper selected"
        }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private var countSummary: String {
        let total = library.wallpapers.count
        let favs = library.favoriteWallpapers.count
        let pictureWord = total == 1 ? "picture" : "pictures"
        let favWord = favs == 1 ? "favorite" : "favorites"
        return "\(total) \(pictureWord) · \(favs) \(favWord)"
    }

    private var canvasBackground: Color {
        colorScheme == .dark ? Color(white: 0.10) : Color(nsColor: .underPageBackgroundColor)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebarView
                .frame(width: 288)
                .background(VisualEffectSurface(material: .sidebar, blendingMode: .behindWindow))

            Divider()
                .opacity(0.65)

            mainContentView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(canvasBackground)
        }
        .ignoresSafeArea(.container, edges: .top)
        .alert("Move wallpaper to Trash?", isPresented: Binding(
            get: { trashCandidate != nil },
            set: { if !$0 { trashCandidate = nil } }
        ), presenting: trashCandidate) { item in
            Button("Cancel", role: .cancel) {}
            Button("Move to Trash", role: .destructive) {
                do { try library.moveToTrash(item) }
                catch { trashError = error.localizedDescription }
            }
        } message: { item in
            Text("“\(item.fileName)” will be removed from this folder. You can restore it from Trash.")
        }
        .alert("Couldn’t move wallpaper to Trash", isPresented: Binding(
            get: { trashError != nil },
            set: { if !$0 { trashError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(trashError ?? "")
        }
        .sheet(item: $previewItem) { item in
            WallpaperPreviewView(
                item: item,
                settingsStore: settingsStore,
                library: library,
                engine: engine
            )
        }
        .sheet(item: $previewSearchResult) { result in
            SearchResultPreviewView(
                result: result,
                downloader: downloader
            )
        }
    }

    // MARK: - Photomator-Style Sidebar

    private var sidebarView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                // Active wallpaper + Next Wallpaper quick card
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Group {
                            if let activeItem = activeWallpaperItem {
                                WallpaperThumbnailImage(
                                    item: activeItem,
                                    thumbnailCache: library.thumbnailCache,
                                    maxPixelSize: 160,
                                    contentMode: .fill
                                )
                            } else {
                                ZStack {
                                    Color.primary.opacity(0.08)
                                    Image(systemName: "photo.on.rectangle.angled")
                                        .font(.system(size: 16))
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(width: 52, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                        )

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text("Now Playing")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                if settingsStore.settings.pinnedWallpaperPath != nil {
                                    Text("Kept")
                                        .font(.system(size: 9.5, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                            Text(currentWallpaperName)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    if let credit = activeWallpaperItem?.credit { PhotoCreditView(credit: credit) }

                    Button {
                        engine.nextWallpaper()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "forward.fill")
                            Text("Next Wallpaper")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(library.wallpapers.isEmpty)
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(colorScheme == .dark ? Color.white.opacity(0.065) : Color.black.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.08),
                            lineWidth: 0.75
                        )
                )

                // Download panel
                SidebarPanelCard(title: "Download", systemImage: "arrow.down.circle") {
                    Picker("Source", selection: Binding(
                        get: { settingsStore.settings.wallpaperSource },
                        set: { source in
                            apiKeyInput = ""
                            isEditingAPIKey = false
                            downloader.closeSearchResults()
                            settingsStore.setWallpaperSource(source)
                        }
                    )) {
                        ForEach(WallpaperSource.allCases) { source in
                            Text(source.displayName).tag(source)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .disabled(downloader.isBusy)

                    if settingsStore.settings.wallpaperSource == .wallhaven {
                        let availableLevels = WallhavenPurity.availableLevels(
                            hasAPIKey: settingsStore.hasWallhavenAPIKey
                        )
                        Picker("Search level", selection: Binding(
                            get: {
                                let current = settingsStore.settings.wallhavenPurity
                                return availableLevels.contains(current) ? current : .safe
                            },
                            set: { settingsStore.setWallhavenPurity($0) }
                        )) {
                            ForEach(availableLevels) { purity in
                                Text(purity.displayName).tag(purity)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .disabled(downloader.isBusy)

                        wallhavenFilters
                            .disabled(downloader.isBusy)
                    }
                    apiKeySection

                    // Search field with icon and clear button
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)

                        TextField("e.g. dark mountains", text: $downloader.searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .disabled(downloader.isBusy)
                            .onSubmit {
                                if downloader.canStartSearch {
                                    downloader.startSearch()
                                }
                            }

                        if !downloader.searchQuery.isEmpty && !downloader.isBusy {
                            Button {
                                downloader.searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(colorScheme == .dark ? Color.black.opacity(0.28) : Color.white.opacity(0.85))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.75)
                    )

                    HStack(spacing: 8) {
                        Button {
                            downloader.startSearch()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "magnifyingglass")
                                Text("Search")
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                        .disabled(!downloader.canStartSearch)

                        if downloader.isBusy {
                            Button("Stop") {
                                downloader.cancelCurrentOperation()
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    Text("4K+ landscape (3840×2160+) saved to \(folderDisplayName).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let progressMessage = downloader.progressMessage {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text(progressMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if let errorMessage = downloader.errorMessage {
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .padding(.top, 1)
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else if let statusMessage = downloader.statusMessage {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // Options panel (all 5 toggles preserved)
                SidebarPanelCard(title: "Options", systemImage: "slider.horizontal.3") {
                    // 1. Change automatically + hourly/daily picker
                    VStack(alignment: .leading, spacing: 8) {
                        SidebarSwitchRow(
                            title: "Change automatically",
                            isOn: Binding(
                                get: { settingsStore.settings.changeAutomatically },
                                set: { settingsStore.setChangeAutomatically($0) }
                            )
                        )

                        if settingsStore.settings.changeAutomatically {
                            Picker("Interval", selection: Binding(
                                get: { settingsStore.settings.changeInterval },
                                set: { settingsStore.setChangeInterval($0) }
                            )) {
                                ForEach(ChangeInterval.allCases) { interval in
                                    Text(interval.displayName).tag(interval)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                        }
                    }

                    Divider().opacity(0.45)

                    // 2. Shuffle
                    VStack(alignment: .leading, spacing: 3) {
                        SidebarSwitchRow(
                            title: "Shuffle",
                            isOn: Binding(
                                get: { settingsStore.settings.shuffle },
                                set: { settingsStore.setShuffle($0) }
                            )
                        )
                        Text("When off, goes in order by file name.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Divider().opacity(0.45)

                    // 3. Different picture on each screen
                    VStack(alignment: .leading, spacing: 3) {
                        SidebarSwitchRow(
                            title: "Different picture on each screen",
                            isOn: Binding(
                                get: { settingsStore.settings.differentPerScreen },
                                set: { settingsStore.setDifferentPerScreen($0) }
                            )
                        )
                        Text("When off, every screen gets the same one.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Divider().opacity(0.45)

                    // 4. Favorites only
                    VStack(alignment: .leading, spacing: 5) {
                        SidebarSwitchRow(
                            title: "Favorites only",
                            isOn: Binding(
                                get: { settingsStore.settings.favoritesOnly },
                                set: { settingsStore.setFavoritesOnly($0) }
                            )
                        )

                        if let notice = engine.favoritesFallbackNotice {
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "info.circle")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 1)
                                Text(notice)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        } else {
                            Text("Uses only starred pictures for changes.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider().opacity(0.45)

                    // 5. Open when the Mac starts
                    VStack(alignment: .leading, spacing: 4) {
                        SidebarSwitchRow(
                            title: "Open when the Mac starts",
                            isOn: Binding(
                                get: { settingsStore.settings.launchAtLogin },
                                set: { settingsStore.setLaunchAtLogin($0) }
                            )
                        )

                        if let loginError = settingsStore.launchAtLoginError {
                            Text(loginError)
                                .font(.caption2)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                // Folder panel
                SidebarPanelCard(title: "Folder", systemImage: "folder") {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(folderDisplayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(settingsStore.settings.folderPath)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    .help(settingsStore.settings.folderPath)

                    HStack(spacing: 8) {
                        Button("Choose…") {
                            library.chooseFolder()
                        }
                        .controlSize(.small)

                        Button("Open Folder") {
                            library.openCurrentFolderInFinder()
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(.top, 38)
            .padding(.horizontal, 14)
            .padding(.bottom, 18)
        }
    }

    private var wallhavenFilters: some View {
        let filters = settingsStore.settings.wallhavenFilters
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Sort by", selection: Binding(
                get: { filters.sorting },
                set: { sort in
                    var updated = filters
                    updated.sorting = sort
                    settingsStore.setWallhavenFilters(updated)
                }
            )) {
                ForEach(WallhavenSort.allCases, id: \.self) { sort in
                    Text(sort.rawValue.capitalized).tag(sort)
                }
            }
            .controlSize(.small)
            HStack(spacing: 8) {
                ForEach(WallhavenCategory.allCases, id: \.self) { category in
                    Toggle(category.rawValue.capitalized, isOn: Binding(
                        get: { filters.categories.contains(category) },
                        set: { enabled in
                            var updated = filters
                            if enabled { updated.categories.insert(category) }
                            else { updated.categories.remove(category) }
                            settingsStore.setWallhavenFilters(updated)
                        }
                    ))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .disabled(filters.categories == [category])
                }
            }
        }
    }

    private var isUnsplash: Bool { settingsStore.settings.wallpaperSource == .unsplash }

    private var apiKeySection: some View {
        let saved = isUnsplash ? settingsStore.hasUnsplashKey : settingsStore.hasWallhavenAPIKey
        let label = isUnsplash ? "Unsplash Access Key" : (saved ? "Update Wallhaven API key" : "Wallhaven API key (for NSFW)")
        return VStack(alignment: .leading, spacing: 6) {
            if saved && !isEditingAPIKey {
                HStack(spacing: 6) {
                    Image(systemName: "key.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.green)
                    Text("API key saved in Keychain")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Change") {
                        apiKeyInput = ""
                        isEditingAPIKey = true
                    }
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .disabled(downloader.isBusy)

                    Button("Remove") {
                        if isUnsplash { settingsStore.clearUnsplashKey() }
                        else { settingsStore.clearWallhavenAPIKey() }
                        downloader.closeSearchResults()
                        apiKeyInput = ""
                        isEditingAPIKey = false
                    }
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.red)
                    .disabled(downloader.isBusy)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                        Text(label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 6) {
                        SecureField(isUnsplash ? "Paste Access Key" : "Paste API key", text: $apiKeyInput)
                            .textFieldStyle(.roundedBorder)
                            .controlSize(.small)
                            .disabled(downloader.isBusy)
                            .onSubmit {
                                saveEnteredAPIKey()
                            }

                        Button("Save") {
                            saveEnteredAPIKey()
                        }
                        .controlSize(.small)
                        .disabled(apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || downloader.isBusy)

                        if isEditingAPIKey {
                            Button("Cancel") {
                                apiKeyInput = ""
                                isEditingAPIKey = false
                                if isUnsplash { settingsStore.unsplashKeyError = nil }
                                else { settingsStore.wallhavenAPIKeyError = nil }
                            }
                            .controlSize(.small)
                        }
                    }

                    if !saved {
                        Text(isUnsplash ? "Use your own approved app’s Access Key. Stored in macOS Keychain." : "Stored in macOS Keychain. Add a key to show NSFW.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            if let keyError = isUnsplash ? settingsStore.unsplashKeyError : settingsStore.wallhavenAPIKeyError {
                Text(keyError)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(colorScheme == .dark ? Color.black.opacity(0.20) : Color.black.opacity(0.03))
        )
    }

    private func saveEnteredAPIKey() {
        let saved = isUnsplash ? settingsStore.saveUnsplashKey(apiKeyInput) : settingsStore.saveWallhavenAPIKey(apiKeyInput)
        if saved {
            apiKeyInput = ""
            isEditingAPIKey = false
        }
    }

    // MARK: - Main Gallery Canvas

    @ViewBuilder
    private var mainContentView: some View {
        if downloader.isShowingSearchResults {
            searchResultsContentView
        } else {
            localWallpapersContentView
        }
    }

    private var searchResultsContentView: some View {
        Group {
            if downloader.searchResults.isEmpty && downloader.isSearching {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("Searching \(downloader.activeSearchSource.displayName)…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if downloader.searchResults.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 40))
                        .foregroundStyle(.secondary)
                    Text("No results to show")
                        .font(.title3.weight(.semibold))
                    Text(downloader.errorMessage ?? downloader.statusMessage ?? "Try different keywords or switch wallpaper sources.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)
                    if downloader.canLoadMore && downloader.errorMessage == nil {
                        Button("Show 10 More") { downloader.loadMoreResults() }
                    }
                    Button("Back to Wallpapers") {
                        downloader.closeSearchResults()
                    }
                    .buttonStyle(.bordered)
                    .padding(.top, 4)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 22) {
                        LazyVGrid(columns: gridColumns, spacing: 20) {
                            ForEach(downloader.searchResults) { result in
                                galleryGridCell {
                                    SearchResultTile(
                                        result: result,
                                        thumbnailCache: downloader.thumbnailCache,
                                        isSelected: downloader.isSelected(result),
                                        isSaved: downloader.isSaved(result),
                                        isDisabled: downloader.isDownloading,
                                        onOpenPreview: {
                                            previewSearchResult = result
                                        },
                                        onToggleSelection: {
                                            downloader.toggleSelection(for: result)
                                        },
                                        onOpenPage: {
                                            downloader.openPage(for: result)
                                        }
                                    )
                                }
                            }
                        }

                        if downloader.canLoadMore {
                            Button {
                                downloader.loadMoreResults()
                            } label: {
                                HStack(spacing: 8) {
                                    if downloader.isSearching {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Image(systemName: "plus.circle")
                                    }
                                    Text("Show 10 More")
                                }
                                .padding(.horizontal, 6)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                            .disabled(downloader.isBusy)
                            .padding(.bottom, 10)
                        }
                    }
                    .padding(22)
                }
            }
        }
        .frostedGridHeader {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Search Results")
                            .lineLimit(1)
                            .font(.system(size: 16, weight: .semibold))
                        Text("\(downloader.activeSearchSource.displayName) · \"\(downloader.activeSearchTitle)\" · \(downloader.searchResults.count) shown")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer()

                    Button {
                        downloader.refreshResults()
                    } label: {
                        ViewThatFits(in: .horizontal) {
                            Label("Refresh", systemImage: "arrow.clockwise").fixedSize()
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .accessibilityLabel("Refresh")
                    .help("Refresh with a new selection (⌘R)")
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(downloader.isBusy)

                    if !downloader.selectableResults.isEmpty {
                        if downloader.selectedCount > 0 {
                            Button("Clear") {
                                downloader.clearSelection()
                            }
                            .buttonStyle(.bordered)
                            .disabled(downloader.isBusy)
                        } else {
                            Button("Select All") {
                                downloader.selectAllAvailable()
                            }
                            .buttonStyle(.bordered)
                            .disabled(downloader.isBusy)
                        }
                    }

                    Button {
                        downloader.downloadSelected()
                    } label: {
                        if downloader.selectedCount > 0 {
                            Text("Download selected (\(downloader.selectedCount))")
                        } else {
                            Text("Download selected")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!downloader.canDownloadSelected)

                    Button("Back to Wallpapers") {
                        filter = .all
                        downloader.closeSearchResults()
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.top, 26)
                .padding(.bottom, 12)
                .padding(.horizontal, 22)

                if let progressMessage = downloader.progressMessage {
                    Divider().opacity(0.45)
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(progressMessage)
                            .font(.callout)
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                } else if let errorMessage = downloader.errorMessage {
                    Divider().opacity(0.45)
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.callout)
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 8)
                    .background(Color.red.opacity(0.10))
                } else if let statusMessage = downloader.statusMessage {
                    Divider().opacity(0.45)
                    HStack(spacing: 8) {
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if !downloader.savedResultIDs.isEmpty {
                            Button("View Wallpapers") {
                                filter = .all
                                downloader.closeSearchResults()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 7)
                }
            }
        }
    }

    private var localWallpapersContentView: some View {
        Group {
            if library.folderMissing {
                missingFolderEmptyState
            } else if library.wallpapers.isEmpty {
                emptyFolderState
            } else if displayedWallpapers.isEmpty && filter == .favorites {
                emptyFavoritesFilterState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: gridColumns, spacing: 20) {
                        ForEach(displayedWallpapers) { item in
                            galleryGridCell {
                                WallpaperGridTile(
                                    item: item,
                                    thumbnailCache: library.thumbnailCache,
                                    isFavorite: settingsStore.isFavorite(item.path),
                                    isCurrent: engine.isCurrentWallpaper(item.path),
                                    isKept: engine.isPinnedWallpaper(item.path),
                                    onOpenPreview: {
                                        previewItem = item
                                    },
                                    onTrash: { trashCandidate = item },
                                    onToggleFavorite: {
                                        settingsStore.toggleFavorite(item.path)
                                    }
                                )
                            }
                        }
                    }
                    .padding(22)
                }
            }
        }
        .frostedGridHeader {
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wallpapers")
                            .font(.system(size: 16, weight: .semibold))
                        Text(countSummary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if !library.wallpapers.isEmpty {
                        HStack(spacing: 6) {
                            Image(systemName: "photo")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                            Slider(
                                value: $tileWidth,
                                in: GalleryGridMetrics.minTileWidth...GalleryGridMetrics.maxTileWidth
                            )
                            .frame(width: 86)
                            .controlSize(.small)
                            .help("Adjust thumbnail size")
                            Image(systemName: "photo")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                        }

                        Picker("Show", selection: $filter) {
                            ForEach(WallpaperGridFilter.allCases) { option in
                                Text(option.label).tag(option)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 164)
                    }
                }
                .padding(.top, 26)
                .padding(.bottom, 12)
                .padding(.horizontal, 22)

                if let errorMessage = engine.lastErrorMessage ?? library.folderErrorMessage {
                    Divider().opacity(0.45)
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.callout)
                        Spacer()
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(Color.red.opacity(0.10))
                }
            }
        }
    }

    private var emptyFolderState: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 46))
                .foregroundStyle(.secondary)

            Text("Your wallpaper folder is empty")
                .font(.title3.weight(.semibold))

            Text("Add JPG, PNG, or HEIC pictures to \(folderDisplayName), or search Wallhaven and Unsplash in the sidebar.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 400)

            HStack(spacing: 10) {
                Button("Open Folder") {
                    library.openCurrentFolderInFinder()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button("Choose Different Folder…") {
                    library.chooseFolder()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var missingFolderEmptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 46))
                .foregroundStyle(.secondary)

            Text("Wallpaper folder not found")
                .font(.title3.weight(.semibold))

            Text("The selected folder is no longer available. Choose another folder or open its parent folder.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

            HStack(spacing: 10) {
                Button("Choose Folder…") {
                    library.chooseFolder()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button("Open Folder") {
                    library.openCurrentFolderInFinder()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyFavoritesFilterState: some View {
        VStack(spacing: 12) {
            Image(systemName: "star")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)

            Text("No favorite wallpapers yet")
                .font(.title3.weight(.semibold))

            Text("Click any wallpaper and tap the star button to add it to your favorites.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)

            Button("Show All Wallpapers") {
                filter = .all
            }
            .buttonStyle(.bordered)
            .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
