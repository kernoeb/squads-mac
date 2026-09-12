// Draws the Squads app icon and writes an .iconset.
//
//   swift Tools/make-icon.swift AppIcon.iconset
//
// The mark is a chat bubble with three dots. Everything is laid out on a 1024
// grid and scaled, so it stays sharp at 16 px.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// macOS icons sit inside their canvas: an 824 pt body on a 1024 pt grid.
let grid: CGFloat = 1024
let bodyInset: CGFloat = 100
let bodyRadius: CGFloat = 185
let centre = grid / 2

// macOS bakes one image into the .icns, so an app icon cannot follow the
// system appearance. One dark tile it is: it reads on either desktop.
// The colours are Theme.dark from Sources/SquadsMac/Theme.swift.
let groundTop = CGColor(red: 0.086, green: 0.098, blue: 0.133, alpha: 1)  // #161922 panel
let groundBottom = CGColor(red: 0.059, green: 0.067, blue: 0.082, alpha: 1)  // #0F1115 background
let bubbleTop = CGColor(red: 0.490, green: 0.812, blue: 1.000, alpha: 1)  // #7DCFFF mark
let bubbleBottom = CGColor(red: 0.478, green: 0.635, blue: 0.969, alpha: 1)  // #7AA2F7 accent

let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.iconset"

// MARK: - The bubble

/// A rounded bubble with a tail at the bottom left, holding three dots. The
/// group is placed from its own height, so it is centred by construction.
enum Bubble {
    // Sizes are multiples of 64, one pixel of the 16 pt icon. Off the grid the
    // dots blur into one dark band there.
    static let width: CGFloat = 640
    static let height: CGFloat = 384
    static let radius: CGFloat = 144
    static let tailDepth: CGFloat = 128

    static var top: CGFloat { centre + (height + tailDepth) / 2 }
    static var bottom: CGFloat { top - height }

    static var box: CGRect {
        CGRect(x: centre - width / 2, y: bottom, width: width, height: height)
    }

    static let dotRadius: CGFloat = 64
    static let dotGap: CGFloat = 192

    static func dot(_ index: Int) -> CGRect {
        let x = centre + CGFloat(index - 1) * dotGap
        let y = bottom + height / 2
        return CGRect(
            x: x - dotRadius, y: y - dotRadius,
            width: dotRadius * 2, height: dotRadius * 2
        )
    }

    /// The tail starts well inside the bubble, so the two shapes fill as one.
    static var tail: CGPath {
        let tip = CGPoint(x: 268, y: bottom - tailDepth)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 560, y: bottom + 20))
        path.addLine(to: CGPoint(x: 291, y: bottom - 116))
        path.addQuadCurve(to: CGPoint(x: 276, y: bottom - 110), control: tip)
        path.addLine(to: CGPoint(x: 336, y: bottom + 20))
        path.closeSubpath()
        return path
    }
}

// MARK: - Drawing

func render(_ pixels: Int) -> CGImage {
    let context = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.interpolationQuality = .high
    context.setAllowsAntialiasing(true)
    context.scaleBy(x: CGFloat(pixels) / grid, y: CGFloat(pixels) / grid)

    drawGround(context)
    drawGlow(context)
    drawBubble(context)
    return context.makeImage()!
}

func drawGround(_ context: CGContext) {
    let body = CGRect(
        x: bodyInset,
        y: bodyInset,
        width: grid - bodyInset * 2,
        height: grid - bodyInset * 2
    )
    let squircle = CGPath(
        roundedRect: body,
        cornerWidth: bodyRadius,
        cornerHeight: bodyRadius,
        transform: nil
    )

    context.saveGState()
    context.addPath(squircle)
    context.clip()
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [groundTop, groundBottom] as CFArray,
        locations: [0, 1]
    )!
    context.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: body.maxY),
        end: CGPoint(x: 0, y: body.minY),
        options: []
    )
    context.restoreGState()

    // A hairline of light along the edge, the way macOS icons catch it.
    context.saveGState()
    context.addPath(squircle)
    context.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.09))
    context.setLineWidth(3)
    context.strokePath()
    context.restoreGState()
}

/// The blue haze the app's glass gives off. It only shows on the large sizes.
func drawGlow(_ context: CGContext) {
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
            CGColor(red: 0.478, green: 0.635, blue: 0.969, alpha: 0.22),
            CGColor(red: 0.478, green: 0.635, blue: 0.969, alpha: 0),
        ] as CFArray,
        locations: [0, 1]
    )!
    let middle = CGPoint(x: centre, y: Bubble.bottom + Bubble.height / 2)

    context.saveGState()
    context.addPath(
        CGPath(
            roundedRect: CGRect(
                x: bodyInset, y: bodyInset,
                width: grid - bodyInset * 2, height: grid - bodyInset * 2
            ),
            cornerWidth: bodyRadius, cornerHeight: bodyRadius, transform: nil
        )
    )
    context.clip()
    context.drawRadialGradient(
        gradient,
        startCenter: middle, startRadius: 150,
        endCenter: middle, endRadius: 520,
        options: []
    )
    context.restoreGState()
}

func drawBubble(_ context: CGContext) {
    let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [bubbleTop, bubbleBottom] as CFArray,
        locations: [0, 1]
    )!
    let body = CGPath(
        roundedRect: Bubble.box,
        cornerWidth: Bubble.radius,
        cornerHeight: Bubble.radius,
        transform: nil
    )

    // Body and tail are painted in turn: in one path their overlap would
    // cancel, and the winding of a rounded rect is not ours to choose.
    for path in [body, Bubble.tail] {
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: 0, y: Bubble.top),
            end: CGPoint(x: 0, y: Bubble.bottom - Bubble.tailDepth),
            options: []
        )
        context.restoreGState()
    }

    // The dots are the app's own background, so they read as holes in the glass.
    context.saveGState()
    context.setFillColor(groundBottom)
    for index in 0..<3 {
        context.addEllipse(in: Bubble.dot(index))
    }
    context.fillPath()
    context.restoreGState()
}

// MARK: - Output

func write(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL, UTType.png.identifier as CFString, 1, nil
    ) else {
        fatalError("cannot write \(url.path)")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("cannot finalize \(url.path)")
    }
}

let output = URL(filePath: outputPath)
try? FileManager.default.removeItem(at: output)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

// The set iconutil expects: each point size at 1x and 2x.
for points in [16, 32, 128, 256, 512] {
    write(render(points), to: output.appending(path: "icon_\(points)x\(points).png"))
    write(render(points * 2), to: output.appending(path: "icon_\(points)x\(points)@2x.png"))
}

print("wrote \(output.path)")
