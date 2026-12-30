import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 在构建时按 macOS 的 1× 和 2× 尺寸绘制图标，不启动应用或依赖外部图片。
let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let rgb = CGColorSpaceCreateDeviceRGB()
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let pixels = base * scale
        let suffix = scale == 2 ? "@2x" : ""
        let file = directory.appendingPathComponent("icon_\(base)x\(base)\(suffix).png")
        let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                            space: rgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: CGFloat(pixels) / 100, y: CGFloat(pixels) / 100)
        let shape = CGPath(roundedRect: CGRect(x: 7, y: 7, width: 86, height: 86),
                           cornerWidth: 20, cornerHeight: 20, transform: nil)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -2), blur: 4,
                      color: CGColor(gray: 0, alpha: 0.28))
        ctx.addPath(shape)
        ctx.fillPath()
        ctx.restoreGState()
        ctx.addPath(shape)
        ctx.clip()
        // 逐行插值省去渐变抖动，避免图标噪声占据大部分压缩包。
        ctx.saveGState()
        ctx.setShouldAntialias(false)
        for y in 0..<pixels {
            let t = CGFloat(y) / CGFloat(pixels)
            ctx.setFillColor(red: 0.09 + 0.11 * t, green: 0.24 + 0.54 * t, blue: 0.80 + 0.2 * t, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 100 * t, width: 100, height: 100 / CGFloat(pixels)))
        }
        ctx.restoreGState()
        ctx.setStrokeColor(CGColor(gray: 1, alpha: 1))
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(pixels <= 32 ? 6 : 5)
        ctx.move(to: CGPoint(x: 25, y: 69))
        ctx.addLine(to: CGPoint(x: 75, y: 69))
        ctx.strokePath()
        ctx.move(to: CGPoint(x: 24, y: 44))
        ctx.addLines(between: [CGPoint(x: 24, y: 44), CGPoint(x: 32, y: 56), CGPoint(x: 68, y: 56),
                               CGPoint(x: 76, y: 44), CGPoint(x: 76, y: 30), CGPoint(x: 24, y: 30)])
        ctx.closePath()
        ctx.strokePath()
        ctx.addLines(between: [CGPoint(x: 24, y: 44), CGPoint(x: 40, y: 44), CGPoint(x: 44, y: 39),
                               CGPoint(x: 56, y: 39), CGPoint(x: 60, y: 44), CGPoint(x: 76, y: 44)])
        ctx.strokePath()
        let writer = CGImageDestinationCreateWithURL(file as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, ctx.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(writer))
    }
}
