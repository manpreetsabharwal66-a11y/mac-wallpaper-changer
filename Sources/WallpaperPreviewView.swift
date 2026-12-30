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
            .onChange(of: item) { _ in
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

                    HStack {
                        if let previewImage {
                            Text("\(Int(previewImage.size.width)) × \(Int(previewImage.size.height))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if let credit = item.credit { PhotoCreditView(credit: credit) }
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
                    PhotoStage(image: previewImage)
                } else if isLoading {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading full resolution…")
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

                Button("Set Wallpaper") {
                    engine.setWallpaperNow(item, preferredScreen: NSApp.keyWindow?.screen)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Apply now and keep your automatic change settings")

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
        .task(id: item) {
            isLoading = true
            previewImage = nil
            let fullImage = await FullResolutionImage.load(item.url)
            guard !Task.isCancelled else { return }
            previewImage = fullImage
            isLoading = false
        }
    }
}

struct SearchResultPreviewView: View {
    let result: WallpaperSearchResult
    @ObservedObject var downloader: WallpaperDownloader

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @ViewState private var previewImage: NSImage?
    @ViewState private var isLoadingFull: Bool = true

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
                        if let credit = result.credit {
                            PhotoCreditView(credit: credit)
                        } else {
                            Text(result.source.displayName)
                        }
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
                    PhotoStage(image: previewImage)
                } else if isLoadingFull {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Loading full resolution…")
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
            isLoadingFull = true
            previewImage = nil
            let fullImage = await downloader.loadLargePreviewImage(for: result)
            guard !Task.isCancelled else { return }
            previewImage = fullImage
            isLoadingFull = false
        }
    }
}
