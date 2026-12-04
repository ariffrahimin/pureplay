// Turns square artwork into a macOS-style icon image: the artwork is cropped to a
// square, clipped to the standard rounded-square shape (824 px on a 1024 px canvas)
// and given a soft drop shadow, on a transparent background.
//
//   swift scripts/make-icon.swift <artwork.png> <output-1024.png>

import AppKit
import ImageIO
import UniformTypeIdentifiers

let args = CommandLine.arguments
guard args.count == 3 else {
    FileHandle.standardError.write(Data("usage: make-icon.swift <artwork.png> <output.png>\n".utf8))
    exit(1)
}

guard let source = NSImage(contentsOf: URL(fileURLWithPath: args[1])),
      let artwork = source.cgImage(forProposedRect: nil, context: nil, hints: nil)
else {
    FileHandle.standardError.write(Data("Can't read image: \(args[1])\n".utf8))
    exit(1)
}

let canvas = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824) // Apple's macOS icon grid
let radius: CGFloat = 185

guard let context = CGContext(
    data: nil, width: canvas, height: canvas, bitsPerComponent: 8, bytesPerRow: 0,
    space: CGColorSpace(name: CGColorSpace.sRGB)!,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else { exit(1) }
context.interpolationQuality = .high

let shape = CGPath(roundedRect: body, cornerWidth: radius, cornerHeight: radius, transform: nil)

// Drop shadow under the tile.
context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: CGColor(gray: 0, alpha: 0.35))
context.addPath(shape)
context.setFillColor(CGColor(gray: 0, alpha: 1))
context.fillPath()
context.restoreGState()

// Artwork, centre-cropped to a square and clipped to the tile.
let side = min(artwork.width, artwork.height)
let crop = CGRect(x: (artwork.width - side) / 2, y: (artwork.height - side) / 2, width: side, height: side)
context.saveGState()
context.addPath(shape)
context.clip()
if let square = artwork.cropping(to: crop) {
    context.draw(square, in: body)
}
context.restoreGState()

guard let image = context.makeImage(),
      let destination = CGImageDestinationCreateWithURL(
          URL(fileURLWithPath: args[2]) as CFURL, UTType.png.identifier as CFString, 1, nil
      )
else { exit(1) }
CGImageDestinationAddImage(destination, image, nil)
exit(CGImageDestinationFinalize(destination) ? 0 : 1)
