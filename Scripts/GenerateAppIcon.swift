import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
enum GenerateAppIcon {
    struct IconEntry {
        let fileName: String
        let pixelSize: Int
    }

    struct IcnsChunkSpec {
        let osType: String
        let pixelSize: Int
    }

    static let iconsetEntries: [IconEntry] = [
        IconEntry(fileName: "icon_16x16.png", pixelSize: 16),
        IconEntry(fileName: "icon_16x16@2x.png", pixelSize: 32),
        IconEntry(fileName: "icon_32x32.png", pixelSize: 32),
        IconEntry(fileName: "icon_32x32@2x.png", pixelSize: 64),
        IconEntry(fileName: "icon_128x128.png", pixelSize: 128),
        IconEntry(fileName: "icon_128x128@2x.png", pixelSize: 256),
        IconEntry(fileName: "icon_256x256.png", pixelSize: 256),
        IconEntry(fileName: "icon_256x256@2x.png", pixelSize: 512),
        IconEntry(fileName: "icon_512x512.png", pixelSize: 512),
        IconEntry(fileName: "icon_512x512@2x.png", pixelSize: 1024),
    ]

    static let icnsChunkSpecs: [IcnsChunkSpec] = [
        IcnsChunkSpec(osType: "icp4", pixelSize: 16),
        IcnsChunkSpec(osType: "icp5", pixelSize: 32),
        IcnsChunkSpec(osType: "icp6", pixelSize: 64),
        IcnsChunkSpec(osType: "ic07", pixelSize: 128),
        IcnsChunkSpec(osType: "ic08", pixelSize: 256),
        IcnsChunkSpec(osType: "ic09", pixelSize: 512),
        IcnsChunkSpec(osType: "ic10", pixelSize: 1024),
        IcnsChunkSpec(osType: "ic11", pixelSize: 32),
        IcnsChunkSpec(osType: "ic12", pixelSize: 64),
        IcnsChunkSpec(osType: "ic13", pixelSize: 256),
        IcnsChunkSpec(osType: "ic14", pixelSize: 512),
    ]

    static func main() {
        let args = CommandLine.arguments
        guard args.count == 3 else {
            fputs("Usage:\n  generate-icon --iconset <AppIcon.iconset>\n  generate-icon --icns <AppIcon.icns>\n", stderr)
            exit(1)
        }

        let mode = args[1]
        let outputURL = URL(fileURLWithPath: args[2])

        do {
            switch mode {
            case "--iconset":
                try writeIconset(to: outputURL)
            case "--icns":
                try writeIcns(to: outputURL)
            default:
                fputs("Unknown option: \(mode)\n", stderr)
                exit(1)
            }
        } catch {
            fputs("Icon generation failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func writeIconset(to folderURL: URL) throws {
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        var pngBySize: [Int: Data] = [:]

        for entry in iconsetEntries {
            let pngData: Data
            if let cached = pngBySize[entry.pixelSize] {
                pngData = cached
            } else {
                pngData = try renderPNG(pixelSize: entry.pixelSize)
                pngBySize[entry.pixelSize] = pngData
            }
            let fileURL = folderURL.appendingPathComponent(entry.fileName)
            try pngData.write(to: fileURL, options: .atomic)
        }
    }

    private static func writeIcns(to fileURL: URL) throws {
        var pngBySize: [Int: Data] = [:]
        var body = Data()

        for spec in icnsChunkSpecs {
            let pngData: Data
            if let cached = pngBySize[spec.pixelSize] {
                pngData = cached
            } else {
                pngData = try renderPNG(pixelSize: spec.pixelSize)
                pngBySize[spec.pixelSize] = pngData
            }

            let typeBytes = Array(spec.osType.utf8)
            precondition(typeBytes.count == 4)
            body.append(contentsOf: typeBytes)

            var chunkLength = UInt32(8 + pngData.count).bigEndian
            withUnsafeBytes(of: &chunkLength) { body.append(contentsOf: $0) }
            body.append(pngData)
        }

        var icnsData = Data()
        icnsData.append(contentsOf: Array("icns".utf8))
        var totalLength = UInt32(8 + body.count).bigEndian
        withUnsafeBytes(of: &totalLength) { icnsData.append(contentsOf: $0) }
        icnsData.append(body)

        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try icnsData.write(to: fileURL, options: .atomic)
    }

    private static func makeColor(
        _ r: CGFloat,
        _ g: CGFloat,
        _ b: CGFloat,
        _ a: CGFloat = 1.0,
        space: CGColorSpace
    ) -> CGColor {
        let components: [CGFloat] = [r, g, b, a]
        return CGColor(colorSpace: space, components: components)!
    }

    private static func renderPNG(pixelSize: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw NSError(domain: "GenerateAppIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not create CGContext"])
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.interpolationQuality = .high

        // Draw in a normalized 1024x1024 coordinate space (origin bottom-left).
        let scale = CGFloat(pixelSize) / 1024.0
        ctx.scaleBy(x: scale, y: scale)

        // 1. Outer macOS app icon rounded tile with subtle shadow.
        let tileRect = CGRect(x: 96, y: 96, width: 832, height: 832)
        let tileRadius: CGFloat = 186
        let tilePath = CGPath(
            roundedRect: tileRect,
            cornerWidth: tileRadius,
            cornerHeight: tileRadius,
            transform: nil
        )

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -18),
            blur: 30,
            color: makeColor(0.0, 0.0, 0.0, 0.28, space: colorSpace)
        )
        ctx.addPath(tilePath)
        ctx.setFillColor(makeColor(0.11, 0.16, 0.26, 1.0, space: colorSpace))
        ctx.fillPath()
        ctx.restoreGState()

        // Fill tile with a clean deep navy-slate gradient.
        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()
        var tileLocations: [CGFloat] = [0.0, 1.0]
        let tileColors = [
            makeColor(0.18, 0.25, 0.38, 1.0, space: colorSpace),
            makeColor(0.08, 0.12, 0.20, 1.0, space: colorSpace),
        ] as CFArray
        if let tileGrad = CGGradient(colorsSpace: colorSpace, colors: tileColors, locations: &tileLocations) {
            ctx.drawLinearGradient(
                tileGrad,
                start: CGPoint(x: 512, y: tileRect.maxY),
                end: CGPoint(x: 512, y: tileRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Subtle inner rim highlight on outer tile.
        ctx.saveGState()
        let tileStrokeRect = tileRect.insetBy(dx: 3, dy: 3)
        let tileStrokePath = CGPath(
            roundedRect: tileStrokeRect,
            cornerWidth: tileRadius - 3,
            cornerHeight: tileRadius - 3,
            transform: nil
        )
        ctx.addPath(tileStrokePath)
        ctx.setStrokeColor(makeColor(1.0, 1.0, 1.0, 0.14, space: colorSpace))
        ctx.setLineWidth(6)
        ctx.strokePath()
        ctx.restoreGState()

        // 2. Picture frame body (clean crisp light frame inside the tile).
        let frameRect = CGRect(x: 184, y: 214, width: 656, height: 596)
        let frameRadius: CGFloat = 54
        let framePath = CGPath(
            roundedRect: frameRect,
            cornerWidth: frameRadius,
            cornerHeight: frameRadius,
            transform: nil
        )

        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -14),
            blur: 24,
            color: makeColor(0.0, 0.0, 0.0, 0.36, space: colorSpace)
        )
        ctx.addPath(framePath)
        ctx.setFillColor(makeColor(0.96, 0.97, 0.99, 1.0, space: colorSpace))
        ctx.fillPath()
        ctx.restoreGState()

        ctx.saveGState()
        ctx.addPath(framePath)
        ctx.clip()
        var frameLocations: [CGFloat] = [0.0, 1.0]
        let frameColors = [
            makeColor(0.99, 0.99, 1.00, 1.0, space: colorSpace),
            makeColor(0.87, 0.90, 0.94, 1.0, space: colorSpace),
        ] as CFArray
        if let frameGrad = CGGradient(colorsSpace: colorSpace, colors: frameColors, locations: &frameLocations) {
            ctx.drawLinearGradient(
                frameGrad,
                start: CGPoint(x: 512, y: frameRect.maxY),
                end: CGPoint(x: 512, y: frameRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // 3. Picture window opening inside the frame.
        let artRect = frameRect.insetBy(dx: 56, dy: 56)
        let artRadius: CGFloat = 24
        let artPath = CGPath(
            roundedRect: artRect,
            cornerWidth: artRadius,
            cornerHeight: artRadius,
            transform: nil
        )

        ctx.saveGState()
        ctx.addPath(artPath)
        ctx.clip()

        // Sky gradient (clear blue fading to soft light sky).
        var skyLocations: [CGFloat] = [0.0, 0.65, 1.0]
        let skyColors = [
            makeColor(0.16, 0.48, 0.88, 1.0, space: colorSpace),
            makeColor(0.39, 0.72, 0.96, 1.0, space: colorSpace),
            makeColor(0.78, 0.92, 0.99, 1.0, space: colorSpace),
        ] as CFArray
        if let skyGrad = CGGradient(colorsSpace: colorSpace, colors: skyColors, locations: &skyLocations) {
            ctx.drawLinearGradient(
                skyGrad,
                start: CGPoint(x: artRect.midX, y: artRect.maxY),
                end: CGPoint(x: artRect.midX, y: artRect.minY + 120),
                options: []
            )
        }

        // Sun glow and sun disc in upper right.
        let sunCenter = CGPoint(x: artRect.maxX - 132, y: artRect.maxY - 120)
        var glowLocations: [CGFloat] = [0.0, 0.55, 1.0]
        let glowColors = [
            makeColor(1.00, 0.96, 0.66, 0.70, space: colorSpace),
            makeColor(1.00, 0.94, 0.58, 0.22, space: colorSpace),
            makeColor(1.00, 0.94, 0.58, 0.00, space: colorSpace),
        ] as CFArray
        if let glowGrad = CGGradient(colorsSpace: colorSpace, colors: glowColors, locations: &glowLocations) {
            ctx.drawRadialGradient(
                glowGrad,
                startCenter: sunCenter,
                startRadius: 20,
                endCenter: sunCenter,
                endRadius: 112,
                options: []
            )
        }

        let sunRadius: CGFloat = 58
        let sunRect = CGRect(
            x: sunCenter.x - sunRadius,
            y: sunCenter.y - sunRadius,
            width: sunRadius * 2,
            height: sunRadius * 2
        )
        ctx.setFillColor(makeColor(0.99, 0.88, 0.34, 1.0, space: colorSpace))
        ctx.fillEllipse(in: sunRect)

        // Back rolling hill (cool blue-teal).
        let backHill = CGMutablePath()
        backHill.move(to: CGPoint(x: artRect.minX - 20, y: artRect.minY - 20))
        backHill.addLine(to: CGPoint(x: artRect.minX - 20, y: artRect.minY + 205))
        backHill.addCurve(
            to: CGPoint(x: artRect.maxX + 20, y: artRect.minY + 230),
            control1: CGPoint(x: artRect.minX + 185, y: artRect.minY + 295),
            control2: CGPoint(x: artRect.maxX - 155, y: artRect.minY + 345)
        )
        backHill.addLine(to: CGPoint(x: artRect.maxX + 20, y: artRect.minY - 20))
        backHill.closeSubpath()

        ctx.saveGState()
        ctx.addPath(backHill)
        ctx.clip()
        var backHillLocations: [CGFloat] = [0.0, 1.0]
        let backHillColors = [
            makeColor(0.16, 0.62, 0.58, 1.0, space: colorSpace),
            makeColor(0.09, 0.43, 0.45, 1.0, space: colorSpace),
        ] as CFArray
        if let backGrad = CGGradient(colorsSpace: colorSpace, colors: backHillColors, locations: &backHillLocations) {
            ctx.drawLinearGradient(
                backGrad,
                start: CGPoint(x: artRect.midX, y: artRect.minY + 320),
                end: CGPoint(x: artRect.midX, y: artRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Front rolling hill (rich deep emerald-green).
        let frontHill = CGMutablePath()
        frontHill.move(to: CGPoint(x: artRect.minX - 20, y: artRect.minY - 20))
        frontHill.addLine(to: CGPoint(x: artRect.minX - 20, y: artRect.minY + 220))
        frontHill.addCurve(
            to: CGPoint(x: artRect.maxX + 20, y: artRect.minY + 120),
            control1: CGPoint(x: artRect.minX + 150, y: artRect.minY + 305),
            control2: CGPoint(x: artRect.maxX - 180, y: artRect.minY + 85)
        )
        frontHill.addLine(to: CGPoint(x: artRect.maxX + 20, y: artRect.minY - 20))
        frontHill.closeSubpath()

        ctx.saveGState()
        ctx.addPath(frontHill)
        ctx.clip()
        var frontHillLocations: [CGFloat] = [0.0, 1.0]
        let frontHillColors = [
            makeColor(0.11, 0.56, 0.39, 1.0, space: colorSpace),
            makeColor(0.05, 0.34, 0.26, 1.0, space: colorSpace),
        ] as CFArray
        if let frontGrad = CGGradient(colorsSpace: colorSpace, colors: frontHillColors, locations: &frontHillLocations) {
            ctx.drawLinearGradient(
                frontGrad,
                start: CGPoint(x: artRect.midX, y: artRect.minY + 260),
                end: CGPoint(x: artRect.midX, y: artRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        ctx.restoreGState() // End art clip

        // Crisp subtle inner bezel border around the picture opening.
        ctx.saveGState()
        ctx.addPath(artPath)
        ctx.setStrokeColor(makeColor(0.10, 0.16, 0.24, 0.24, space: colorSpace))
        ctx.setLineWidth(6)
        ctx.strokePath()
        ctx.restoreGState()

        guard let cgImage = ctx.makeImage() else {
            throw NSError(domain: "GenerateAppIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create CGImage"])
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw NSError(domain: "GenerateAppIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create PNG destination"])
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw NSError(domain: "GenerateAppIcon", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not finalize PNG data"])
        }

        return mutableData as Data
    }
}
