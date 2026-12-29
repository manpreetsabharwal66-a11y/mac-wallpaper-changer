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

private struct TileClickCatcher: NSViewRepresentable {
    let excludeTopRightCorner: Bool
    let onSingleClick: () -> Void
    let onDoubleClick: (NSScreen?) -> Void

    func makeNSView(context: Context) -> TileClickNSView {
        let view = TileClickNSView()
        view.excludeTopRightCorner = excludeTopRightCorner
        view.onSingleClick = onSingleClick
        view.onDoubleClick = onDoubleClick
        return view
    }

    func updateNSView(_ nsView: TileClickNSView, context: Context) {
        nsView.excludeTopRightCorner = excludeTopRightCorner
        nsView.onSingleClick = onSingleClick
        nsView.onDoubleClick = onDoubleClick
    }
}

private final class TileClickNSView: NSView {
    var excludeTopRightCorner = false
    var onSingleClick: (() -> Void)?
    var onDoubleClick: ((NSScreen?) -> Void)?

    private var pendingSingleClick: DispatchWorkItem?
    private var trackingMouseDown = false

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if excludeTopRightCorner {
            let starArea = NSRect(x: bounds.width - 38, y: 0, width: 38, height: 38)
            if starArea.contains(local) {
                return nil
            }
        }
        return self
    }

    override func mouseDown(with event: NSEvent) {
        guard event.buttonNumber == 0 else {
            super.mouseDown(with: event)
            return
        }
        trackingMouseDown = true
        if event.clickCount >= 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard trackingMouseDown, event.buttonNumber == 0 else {
            super.mouseUp(with: event)
            return
        }
        trackingMouseDown = false

        let location = convert(event.locationInWindow, from: nil)
        guard bounds.contains(location) else {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            return
        }

        if event.clickCount == 1 {
            pendingSingleClick?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                self?.pendingSingleClick = nil
                self?.onSingleClick?()
            }
            pendingSingleClick = workItem
            let delay = min(max(NSEvent.doubleClickInterval, 0.18), 0.35)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
        } else if event.clickCount == 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            onDoubleClick?(window?.screen)
        } else {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    deinit {
        pendingSingleClick?.cancel()
    }
}

private struct SidebarSwitchRow: View {
    let title: String
    let isOn: Binding<Bool>

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(title)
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
    let onDoubleClick: (NSScreen?) -> Void
    let onToggleFavorite: () -> Void

    @ViewState private var isHovering = false

    private var borderColor: Color {
        if isKept || isCurrent {
            return Color.accentColor
        }
        return isHovering ? Color.primary.opacity(0.28) : Color.primary.opacity(0.12)
    }

    private var borderWidth: CGFloat {
        (isKept || isCurrent) ? 2.5 : 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                WallpaperThumbnailImage(
                    item: item,
                    thumbnailCache: thumbnailCache,
                    maxPixelSize: 480,
                    contentMode: .fill
                )
                .aspectRatio(16.0 / 10.0, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    TileClickCatcher(
                        excludeTopRightCorner: isFavorite || isHovering,
                        onSingleClick: onOpenPreview,
                        onDoubleClick: onDoubleClick
                    )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                        .allowsHitTesting(false)
                )

                // Top badges: status on left, favorite star on right
                VStack {
                    HStack(alignment: .top, spacing: 6) {
                        if isKept {
                            HStack(spacing: 4) {
                                Image(systemName: "pin.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Kept")
                                    .font(.caption2.weight(.semibold))
                            }
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(.ultraThinMaterial, in: Capsule())
                            .foregroundStyle(.primary)
                            .allowsHitTesting(false)
                        } else if isCurrent {
                            Text("Current")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.ultraThinMaterial, in: Capsule())
                                .foregroundStyle(.primary)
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
                                    .frame(width: 26, height: 26)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
                        }
                    }
                    .padding(7)

                    Spacer()
                }
            }

            Text(item.fileName)
                .font(.caption)
                .foregroundStyle((isKept || isCurrent) ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 2)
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

    @ViewState private var previewItem: WallpaperItem?
    @ViewState private var filter: WallpaperGridFilter = .all

    private let gridColumns: [GridItem] = [
        GridItem(.adaptive(minimum: 185, maximum: 240), spacing: 14)
    ]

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

    private var currentWallpaperName: String {
        guard let path = engine.primaryActiveWallpaperPath else {
            return "None selected"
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

    var body: some View {
        HStack(spacing: 0) {
            sidebarView
                .frame(width: 264)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            mainContentView
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
        }
        .sheet(item: $previewItem) { item in
            WallpaperPreviewView(
                item: item,
                settingsStore: settingsStore,
                library: library,
                engine: engine
            )
        }
    }

    // MARK: - Sidebar

    private var sidebarView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 18) {
                // Quick action
                VStack(alignment: .leading, spacing: 8) {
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

                    HStack(spacing: 6) {
                        Text(currentWallpaperName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if settingsStore.settings.pinnedWallpaperPath != nil {
                            Text("Kept")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.16))
                                .foregroundStyle(Color.accentColor)
                                .clipShape(Capsule())
                        }
                    }
                }

                Divider()

                // 5 Toggles down the side of the window
                VStack(alignment: .leading, spacing: 14) {
                    Text("OPTIONS")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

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
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    // 4. Favorites only
                    VStack(alignment: .leading, spacing: 6) {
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
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(.top, 1)
                                Text(notice)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            Text("Uses only starred pictures for changes.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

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
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                Divider()

                // Folder section
                VStack(alignment: .leading, spacing: 8) {
                    Text("FOLDER")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .foregroundStyle(.secondary)
                        Text(folderDisplayName)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .help(settingsStore.settings.folderPath)

                    Text(settingsStore.settings.folderPath)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)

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
            .padding(16)
        }
    }

    // MARK: - Main Grid Area

    private var mainContentView: some View {
        VStack(spacing: 0) {
            // Top bar
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Wallpapers")
                        .font(.title3.weight(.semibold))
                    Text(countSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if !library.wallpapers.isEmpty {
                    Picker("Show", selection: $filter) {
                        ForEach(WallpaperGridFilter.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 170)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // Error banner if needed
            if let errorMessage = engine.lastErrorMessage ?? library.folderErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.primary)
                    Spacer()
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .background(Color.red.opacity(0.10))

                Divider()
            }

            // Content body
            if library.folderMissing {
                missingFolderEmptyState
            } else if library.wallpapers.isEmpty {
                emptyFolderState
            } else if displayedWallpapers.isEmpty && filter == .favorites {
                emptyFavoritesFilterState
            } else {
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: gridColumns, spacing: 16) {
                        ForEach(displayedWallpapers) { item in
                            WallpaperGridTile(
                                item: item,
                                thumbnailCache: library.thumbnailCache,
                                isFavorite: settingsStore.isFavorite(item.path),
                                isCurrent: engine.isCurrentWallpaper(item.path),
                                isKept: engine.isPinnedWallpaper(item.path),
                                onOpenPreview: {
                                    previewItem = item
                                },
                                onDoubleClick: { windowScreen in
                                    engine.setWallpaperFromDoubleClick(item, preferredScreen: windowScreen)
                                },
                                onToggleFavorite: {
                                    settingsStore.toggleFavorite(item.path)
                                }
                            )
                        }
                    }
                    .padding(20)
                }
            }
        }
    }

    private var emptyFolderState: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)

            Text("Your wallpaper folder is empty")
                .font(.title3.weight(.semibold))

            Text("Add JPG, PNG, or HEIC pictures to \(folderDisplayName) and they will appear here automatically.")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)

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
                .font(.system(size: 44))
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
                .font(.system(size: 38))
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
