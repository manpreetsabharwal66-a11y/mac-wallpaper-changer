import AppKit
import ImageIO
import SwiftUI

enum FullResolutionImage {
    // A nonisolated async decode keeps the entire rasterization off the UI thread.
    static func load(_ url: URL) async -> NSImage? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return await decode(data)
    }

    static func decode(_ data: Data) async -> NSImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int,
              let height = info[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= 120_000_000 / height else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let raster = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              !Task.isCancelled else { return nil }
        return NSImage(cgImage: raster, size: NSSize(width: raster.width, height: raster.height))
    }
}

struct PhotoCreditView: View {
    let credit: PhotoCredit

    var body: some View {
        HStack(spacing: 3) {
            Link(credit.name, destination: credit.profile)
                .truncationMode(.tail)
                .help(credit.name)
            Text("on").foregroundStyle(.secondary)
            Link("Unsplash", destination: credit.page).fixedSize()
        }
        .font(.caption)
        .lineLimit(1)
    }
}

struct PhotoStage: View {
    let image: NSImage
    @ViewState private var actualSize = false
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if actualSize {
                ScrollView([.horizontal, .vertical]) {
                    Image(nsImage: image)
                        .resizable()
                        .frame(width: image.size.width / displayScale, height: image.size.height / displayScale)
                }
            } else {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .shadow(color: Color.black.opacity(0.30), radius: 22, y: 10)
                    .padding(26)
            }
            Button(actualSize ? "Fit" : "100%") { actualSize.toggle() }
                .buttonStyle(.bordered)
                .padding(10)
                .help(actualSize ? "Fit image to preview" : "Show actual pixels")
        }
    }
}
