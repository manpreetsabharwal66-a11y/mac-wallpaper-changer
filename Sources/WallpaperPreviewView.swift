import AppKit
import ImageIO
import SwiftUI

struct WallpaperThumbnailImage: View {
    let item: WallpaperItem
    let thumbnailCache: ThumbnailCache
    let maxPixelSize: Int
    var contentMode: ContentMode = .fill

    @ViewState private var image: NSImage?
    @ViewState private var loadOperation: Operation?
    @ViewState private var didFail = false

    var body: some View {
        Color(nsColor: .controlBackgroundColor)
            .overlay {
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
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
            .onAppear {
                startLoading()
            }
            .onChange(of: item.id) { _ in
                startLoading()
            }
            .onDisappear {
                loadOperation?.cancel()
                loadOperation = nil
            }
    }

    private func startLoading() {
        loadOperation?.cancel()
        loadOperation = nil
        didFail = false

        if let cached = thumbnailCache.cachedThumbnail(for: item, maxPixelSize: maxPixelSize) {
            image = cached
            return
        }

        image = nil
        let targetPath = item.path
        loadOperation = thumbnailCache.loadThumbnail(for: item, maxPixelSize: maxPixelSize) { loaded in
            guard item.path == targetPath else { return }
            if let loaded {
                image = loaded
                didFail = false
            } else {
                didFail = true
            }
        }
    }
}

struct WallpaperPreviewView: View {
    let item: WallpaperItem
    @ObservedObject var settingsStore: SettingsStore
    @ObservedObject var library: WallpaperLibrary
    @ObservedObject var engine: WallpaperEngine

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @ViewState private var previewImage: NSImage?
    @ViewState private var isLoading: Bool = true
    @ViewState private var loadOperation: Operation?
    @ViewState private var pixelDimensionsText: String?

    private var isFavorite: Bool {
        settingsStore.isFavorite(item.path)
    }

    private var isKept: Bool {
        engine.isPinnedWallpaper(item.path)
    }

    private var isCurrent: Bool {
        engine.isCurrentWallpaper(item.path)
    }

    private var statusHint: String {
        if isKept {
            return "Kept permanently until you choose another wallpaper."
        }
        if settingsStore.settings.changeAutomatically {
            return "Keeping this wallpaper sets it permanently and turns off automatic changes."
        }
        return "Sets this picture as your permanent wallpaper, even after a restart."
    }

    private var stageBackground: Color {
        colorScheme == .dark ? Color(white: 0.08) : Color(white: 0.93)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top frosted studio header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.fileName)
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let pixelDimensionsText {
                        Text(pixelDimensionsText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if isKept {
                    StudioBadgePill(text: "Kept", systemImage: "pin.fill", tint: .accentColor)
                } else if isCurrent {
                    StudioBadgePill(text: "Current")
                }

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(.bar)

            Divider()
                .opacity(0.65)

            // Studio photo stage
            ZStack {
                stageBackground

                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.20), radius: 22, x: 0, y: 10)
                        .padding(26)
                } else if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading preview…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.system(size: 28))
                            .foregroundStyle(.secondary)
                        Text("Could not load a preview for this picture.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .opacity(0.65)

            // Bottom frosted action bar
            HStack(spacing: 12) {
                Text(statusHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)

                Spacer(minLength: 16)

                Button {
                    settingsStore.toggleFavorite(item.path)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isFavorite ? "star.fill" : "star")
                            .foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                        Text(isFavorite ? "Favorited" : "Favorite")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")

                Button {
                    engine.keepWallpaper(item)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: isKept ? "checkmark.circle.fill" : "pin.fill")
                        Text("Keep this one")
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(.bar)
        }
        .frame(minWidth: 720, idealWidth: 880, maxWidth: 1180, minHeight: 540, idealHeight: 650, maxHeight: 860)
        .onAppear {
            loadPreview()
            loadPixelDimensions()
        }
        .onChange(of: item.id) { _ in
            loadPreview()
            loadPixelDimensions()
        }
        .onDisappear {
            loadOperation?.cancel()
            loadOperation = nil
        }
    }

    private func loadPreview() {
        loadOperation?.cancel()
        loadOperation = nil

        if let highRes = library.thumbnailCache.cachedThumbnail(for: item, maxPixelSize: 1800) {
            previewImage = highRes
            isLoading = false
            return
        }

        if let smallCached = library.thumbnailCache.cachedThumbnail(for: item, maxPixelSize: 480) {
            previewImage = smallCached
            isLoading = false
        } else {
            previewImage = nil
            isLoading = true
        }

        let targetPath = item.path
        loadOperation = library.thumbnailCache.loadThumbnail(for: item, maxPixelSize: 1800) { loaded in
            guard item.path == targetPath else { return }
            if let loaded {
                previewImage = loaded
            }
            isLoading = false
        }
    }

    private func loadPixelDimensions() {
        let url = item.url
        let targetPath = item.path
        pixelDimensionsText = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let dimensions = Self.readPixelDimensions(at: url)
            DispatchQueue.main.async {
                guard item.path == targetPath else { return }
                if let dimensions {
                    pixelDimensionsText = "\(dimensions.width) × \(dimensions.height)"
                }
            }
        }
    }

    private nonisolated static func readPixelDimensions(at url: URL) -> (width: Int, height: Int)? {
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else {
            return nil
        }
        return (width, height)
    }
}

struct SearchResultPreviewView: View {
    let result: WallpaperSearchResult
    @ObservedObject var downloader: WallpaperDownloader

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @ViewState private var previewImage: NSImage?
    @ViewState private var isLoadingFull: Bool = true
    @ViewState private var didFailLoad: Bool = false

    private var isSelected: Bool {
        downloader.isSelected(result)
    }

    private var isSaved: Bool {
        downloader.isSaved(result)
    }

    private var stageBackground: Color {
        colorScheme == .dark ? Color(white: 0.08) : Color(white: 0.93)
    }

    var body: some View {
        VStack(spacing: 0) {
            // Top frosted header
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(result.title?.isEmpty == false ? result.title! : "\(result.source.displayName) Wallpaper")
                        .font(.system(size: 14, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    HStack(spacing: 6) {
                        Text(result.dimensionsText)
                        Text("·")
                        Text(result.source.displayName)
                        Text("·")
                        Text(result.pageHostDisplay)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if isSaved {
                    StudioBadgePill(text: "Saved", systemImage: "checkmark.circle.fill", tint: .green)
                } else if isSelected {
                    StudioBadgePill(text: "Selected", systemImage: "checkmark.circle.fill", tint: .accentColor)
                }

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(.bar)

            Divider()
                .opacity(0.65)

            // Studio photo stage
            ZStack {
                stageBackground

                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.10),
                                    lineWidth: 1
                                )
                        )
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.55 : 0.20), radius: 22, x: 0, y: 10)
                        .padding(26)

                    if isLoadingFull {
                        VStack {
                            Spacer()
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Loading full preview…")
                                    .font(.caption)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.bottom, 14)
                        }
                    }
                } else if isLoadingFull {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading preview…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "photo")
                            .font(.system(size: 32))
                            .foregroundStyle(.secondary)
                        Text("Could not load a larger preview for this result.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Button("Open page in Browser") {
                            downloader.openPage(for: result)
                        }
                        .buttonStyle(.bordered)
                        .padding(.top, 4)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
                .opacity(0.65)

            // Bottom action bar
            HStack(spacing: 12) {
                Button {
                    downloader.openPage(for: result)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "safari")
                        Text("Open page")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help(result.pageURL.absoluteString)

                Spacer(minLength: 16)

                if !isSaved {
                    Button {
                        downloader.toggleSelection(for: result)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            Text(isSelected ? "Selected" : "Select")
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(downloader.isDownloading)

                    Button {
                        downloader.downloadSingle(result)
                    } label: {
                        HStack(spacing: 6) {
                            if downloader.isDownloading {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "arrow.down.circle.fill")
                            }
                            Text("Download")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(downloader.isBusy)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text("Saved to your wallpaper folder")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 14)
            .background(.bar)
        }
        .frame(minWidth: 720, idealWidth: 900, maxWidth: 1180, minHeight: 540, idealHeight: 660, maxHeight: 860)
        .task(id: result.id) {
            didFailLoad = false
            isLoadingFull = true
            if let cachedThumb = downloader.thumbnailCache.cachedImage(for: result.thumbnailURL) {
                previewImage = cachedThumb
            } else {
                previewImage = nil
            }

            if let loaded = await downloader.loadLargePreviewImage(for: result) {
                if !Task.isCancelled {
                    previewImage = loaded
                    didFailLoad = false
                }
            } else if !Task.isCancelled && previewImage == nil {
                didFailLoad = true
            }
            if !Task.isCancelled {
                isLoadingFull = false
            }
        }
    }
}
