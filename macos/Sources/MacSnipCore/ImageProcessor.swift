import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ImageExportFormat {
    case png
    case jpeg

    public static func from(url: URL) -> ImageExportFormat {
        let ext = url.pathExtension.lowercased()
        if ext == "jpg" || ext == "jpeg" {
            return .jpeg
        }
        return .png
    }
}

public enum ImageProcessor {
    public static func crop(_ image: CGImage, x: Int, y: Int, width: Int, height: Int) -> CGImage? {
        let iw = image.width
        let ih = image.height
        guard iw > 0, ih > 0 else { return nil }
        let cx = max(0, min(x, iw - 1))
        let cy = max(0, min(y, ih - 1))
        let cw = max(1, min(width, iw - cx))
        let ch = max(1, min(height, ih - cy))
        return image.cropping(to: CGRect(x: cx, y: cy, width: cw, height: ch))
    }

    public static func applyBlockPixelate(
        pixels: UnsafeMutableBufferPointer<UInt8>,
        width: Int,
        height: Int,
        bytesPerRow: Int? = nil,
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
        blockSize: Int = 12
    ) {
        let stride = bytesPerRow ?? (width * 4)
        guard width > 0, height > 0, stride >= width * 4, pixels.count >= height * stride else { return }
        let minX = max(0, Int(floor(min(x0, x1))))
        let maxX = min(width, Int(ceil(max(x0, x1))))
        let minY = max(0, Int(floor(min(y0, y1))))
        let maxY = min(height, Int(ceil(max(y0, y1))))
        if minX >= maxX || minY >= maxY || blockSize <= 0 { return }

        var by = minY
        while by < maxY {
            let blockEndY = min(by + blockSize, maxY)
            var bx = minX
            while bx < maxX {
                let blockEndX = min(bx + blockSize, maxX)
                var sumR = 0
                var sumG = 0
                var sumB = 0
                var sumA = 0
                var count = 0

                for py in by..<blockEndY {
                    let rowBase = py * stride
                    for px in bx..<blockEndX {
                        let off = rowBase + px * 4
                        sumR += Int(pixels[off])
                        sumG += Int(pixels[off + 1])
                        sumB += Int(pixels[off + 2])
                        sumA += Int(pixels[off + 3])
                        count += 1
                    }
                }
                if count > 0 {
                    let avgR = UInt8(sumR / count)
                    let avgG = UInt8(sumG / count)
                    let avgB = UInt8(sumB / count)
                    let avgA = UInt8(sumA / count)
                    for py in by..<blockEndY {
                        let rowBase = py * stride
                        for px in bx..<blockEndX {
                            let off = rowBase + px * 4
                            pixels[off] = avgR
                            pixels[off + 1] = avgG
                            pixels[off + 2] = avgB
                            pixels[off + 3] = avgA
                        }
                    }
                }
                bx += blockSize
            }
            by += blockSize
        }
    }

    public static func applyBlockPixelate(
        pixels: inout [UInt8],
        width: Int,
        height: Int,
        x0: Double,
        y0: Double,
        x1: Double,
        y1: Double,
        blockSize: Int = 12
    ) {
        pixels.withUnsafeMutableBufferPointer { buf in
            applyBlockPixelate(
                pixels: buf,
                width: width,
                height: height,
                bytesPerRow: width * 4,
                x0: x0,
                y0: y0,
                x1: x1,
                y1: y1,
                blockSize: blockSize
            )
        }
    }

    /// Renders all annotations non-destructively onto a copy of `image` in top-left pixel coordinates.
    public static func flatten(image: CGImage, annotations: [Annotation]) -> CGImage? {
        let w = image.width
        let h = image.height
        guard w > 0, h > 0 else { return nil }

        let bytesPerRow = w * 4
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Draw base image into CGContext (CGContext has Y-up; draw full bounds)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))

        let actualBytesPerRow = ctx.bytesPerRow
        let pixelBuffer: UnsafeMutableBufferPointer<UInt8>? = ctx.data.map { raw in
            UnsafeMutableBufferPointer(
                start: raw.assumingMemoryBound(to: UInt8.self),
                count: h * actualBytesPerRow
            )
        }

        // Switch CGContext transform to top-left origin so image-pixel coords match directly
        ctx.saveGState()
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)

        // Render annotations in a single sequential pass so blur respects exact Z-order
        for ann in annotations {
            switch ann {
            case .blur(let x0, let y0, let x1, let y1):
                if let pixelBuffer = pixelBuffer {
                    ctx.flush()
                    applyBlockPixelate(
                        pixels: pixelBuffer,
                        width: w,
                        height: h,
                        bytesPerRow: actualBytesPerRow,
                        x0: x0,
                        y0: y0,
                        x1: x1,
                        y1: y1,
                        blockSize: 12
                    )
                }
            case .pen(let points, let color, let width):
                drawStroke(ctx: ctx, points: points, color: color, alpha: 1.0, width: width)
            case .highlighter(let points, let color, let width):
                drawStroke(ctx: ctx, points: points, color: color, alpha: 0.35, width: width)
            case .arrow(let start, let end, let color, let width):
                drawArrow(ctx: ctx, start: start, end: end, color: color, width: width)
            case .rect(let x0, let y0, let x1, let y1, let color, let width):
                ctx.setStrokeColor(cgColor(argb: color, alpha: 1.0))
                ctx.setLineWidth(CGFloat(max(1.0, width)))
                let rx = min(x0, x1)
                let ry = min(y0, y1)
                let rw = abs(x1 - x0)
                let rh = abs(y1 - y0)
                ctx.stroke(CGRect(x: rx, y: ry, width: rw, height: rh))
            }
        }
        ctx.restoreGState()

        return ctx.makeImage()
    }

    private static func drawStroke(ctx: CGContext, points: [Point2D], color: UInt32, alpha: CGFloat, width: Double) {
        guard !points.isEmpty else { return }
        let cg = cgColor(argb: color, alpha: alpha)
        if points.count == 1 {
            let p = points[0]
            let r = CGFloat(max(1.0, width * 0.5))
            ctx.setFillColor(cg)
            ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
            return
        }
        ctx.setStrokeColor(cg)
        ctx.setLineWidth(CGFloat(max(1.0, width)))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: points[0].x, y: points[0].y))
        for p in points.dropFirst() {
            ctx.addLine(to: CGPoint(x: p.x, y: p.y))
        }
        ctx.strokePath()
    }

    private static func drawArrow(ctx: CGContext, start: Point2D, end: Point2D, color: UInt32, width: Double) {
        let cg = cgColor(argb: color, alpha: 1.0)
        ctx.setStrokeColor(cg)
        ctx.setLineWidth(CGFloat(max(1.0, width)))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: start.x, y: start.y))
        ctx.addLine(to: CGPoint(x: end.x, y: end.y))

        let angle = atan2(end.y - start.y, end.x - start.x)
        let headLen = max(width * 3.5, 12.0)
        let wing = 0.48
        let p1 = CGPoint(x: end.x - headLen * cos(angle - wing), y: end.y - headLen * sin(angle - wing))
        let p2 = CGPoint(x: end.x - headLen * cos(angle + wing), y: end.y - headLen * sin(angle + wing))
        ctx.move(to: CGPoint(x: end.x, y: end.y))
        ctx.addLine(to: p1)
        ctx.move(to: CGPoint(x: end.x, y: end.y))
        ctx.addLine(to: p2)
        ctx.strokePath()
    }

    private static func cgColor(argb: UInt32, alpha: CGFloat) -> CGColor {
        let r = CGFloat((argb >> 16) & 0xFF) / 255.0
        let g = CGFloat((argb >> 8) & 0xFF) / 255.0
        let b = CGFloat(argb & 0xFF) / 255.0
        return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    public static func encode(_ image: CGImage, format: ImageExportFormat) -> Data? {
        let utType: CFString = (format == .jpeg)
            ? (UTType.jpeg.identifier as CFString)
            : (UTType.png.identifier as CFString)
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, utType, 1, nil) else {
            return nil
        }
        let props: CFDictionary? = (format == .jpeg)
            ? ([kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary)
            : nil
        CGImageDestinationAddImage(dest, image, props)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }
}
