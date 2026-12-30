// PhotomatorTheme.swift
//
// Native macOS studio chrome & gallery layout helpers.
// Grid cell and frosted header layout patterns adapted from IGOLz/ImmichGallery (MIT License).
// See THIRD_PARTY_LICENSES.md for license notices.

import AppKit
import SwiftUI

enum GalleryGridMetrics {
    static let defaultTileWidth: Double = 210
    static let minTileWidth: Double = 155
    static let maxTileWidth: Double = 300
    static let steps: [Double] = [155, 185, 210, 250, 300]
}

/// Native NSVisualEffectView wrapper for authentic macOS sidebar and frosted chrome vibrancy.
struct VisualEffectSurface: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    let blendingMode: NSVisualEffectView.BlendingMode
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}

/// Single-view container for LazyVGrid items (pattern from IGOLz/ImmichGallery `GridCell.swift`).
func galleryGridCell<Content: View>(@ViewBuilder _ content: () -> Content) -> ZStack<Content> {
    ZStack(content: content)
}

extension View {
    /// Pins a frosted Photomator-style header bar above scrolling gallery content
    /// (pattern from IGOLz/ImmichGallery `GridHeaderLayout.swift`).
    @ViewBuilder
    func frostedGridHeader<Header: View>(@ViewBuilder _ header: () -> Header) -> some View {
        self.safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                header()
                Divider()
                    .opacity(0.65)
            }
            .background(.bar)
        }
    }
}

/// Refined grouped sidebar card matching Photomator's dark-mode-friendly native Mac panels.
struct SidebarPanelCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text(title.uppercased())
                    .font(.system(size: 10.5, weight: .semibold))
                    .tracking(0.65)
                    .foregroundStyle(.secondary)
            }

            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.055) : Color.black.opacity(0.035))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.085) : Color.black.opacity(0.07),
                    lineWidth: 0.75
                )
        )
    }
}

/// Subtle frosted status pill used on photo tiles and preview bars.
struct StudioBadgePill: View {
    let text: String
    var systemImage: String? = nil
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 10.5, weight: .semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .foregroundStyle(tint ?? .primary)
        .background {
            if let tint {
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(Capsule().fill(tint.opacity(0.16)))
            } else {
                Capsule()
                    .fill(.ultraThinMaterial)
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
        )
    }
}
