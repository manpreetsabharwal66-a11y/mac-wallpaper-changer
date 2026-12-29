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

    var body: some View {
        VStack(spacing: 0) {
            // Top header
            HStack(spacing: 10) {
                Text(item.fileName)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isKept {
                    Text("Kept")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16))
                        .foregroundStyle(Color.accentColor)
                        .clipShape(Capsule())
                } else if isCurrent {
                    Text("Current")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.16))
                        .foregroundStyle(.secondary)
                        .clipShape(Capsule())
                }

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            // Large preview stage
            ZStack {
                Color(nsColor: .underPageBackgroundColor)

                if let previewImage {
                    Image(nsImage: previewImage)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.22), radius: 14, x: 0, y: 6)
                        .padding(20)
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

            // Bottom action bar with Favorite star and "Keep this one"
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    if let pixelDimensionsText {
                        Text(pixelDimensionsText)
                            .font(.callout.weight(.medium))
                    }
                    Text(statusHint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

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
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 660, idealWidth: 820, maxWidth: 1080, minHeight: 500, idealHeight: 600, maxHeight: 800)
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
