// Rasterize Apple's SF Symbol. This script does not draw or modify any glyph geometry.
// Usage: swift assets/render-symbol.swift [output.png]
import AppKit
import Foundation

let symbolName = "gearshape.arrow.trianglehead.2.clockwise.rotate.90"
let canvas = 1024
let rotationDegrees: CGFloat = 45
let output = CommandLine.arguments.count > 1
    ? CommandLine.arguments[1]
    : URL(fileURLWithPath: CommandLine.arguments[0])
        .deletingLastPathComponent()
        .appendingPathComponent("AppIcon.icon/Assets/symbol.png")
        .path

guard let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) else {
    fputs("找不到系统 SF Symbol：\(symbolName)\n", stderr)
    exit(1)
}
let configuration = NSImage.SymbolConfiguration(pointSize: 700, weight: .regular)
guard let symbol = base.withSymbolConfiguration(configuration) else {
    fputs("无法创建符号配置\n", stderr)
    exit(1)
}
guard let bitmap = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: canvas, pixelsHigh: canvas,
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(1) }
guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = context
context.imageInterpolation = .high
NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: canvas, height: canvas).fill()

// Rotate the whole untouched system glyph around the canvas center by 45° so the
// two arrowhead triangles sit on the lower-left → upper-right diagonal.
context.cgContext.translateBy(x: CGFloat(canvas) / 2, y: CGFloat(canvas) / 2)
context.cgContext.rotate(by: rotationDegrees * .pi / 180)
context.cgContext.translateBy(x: -CGFloat(canvas) / 2, y: -CGFloat(canvas) / 2)

// Center the untouched system glyph on the 1024×1024 Icon Composer canvas.
let sourceSize = symbol.size
let scale = min(CGFloat(canvas) * 0.94 / sourceSize.width,
                CGFloat(canvas) * 0.94 / sourceSize.height)
let width = sourceSize.width * scale
let height = sourceSize.height * scale
let rect = NSRect(x: (CGFloat(canvas) - width) / 2,
                  y: (CGFloat(canvas) - height) / 2,
                  width: width, height: height)
symbol.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
            respectFlipped: true,
            hints: [.interpolation: NSImageInterpolation.high.rawValue])
NSGraphicsContext.restoreGraphicsState()

guard let png = bitmap.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: output))
print("已渲染 \(symbolName) → \(output)")
