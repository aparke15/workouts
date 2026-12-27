import Metal
import SwiftUI

/// Paint the outlines packed from exerciseContours.ts onto the trunk, arm and
/// leg charts, as in exerciseTexture.ts. The back wraps across the seam.
enum DemoAtlas {
    /// The theme colors the atlas paints with, the same five tokens as
    /// exerciseTexture.ts. Equal palettes make equal atlases, so a view can
    /// repaint only when one of these colors changes.
    struct Palette: Equatable {
        let raised, hit, line, panel, faint: Color

        init(_ theme: WorkoutTheme) {
            raised = theme.raised
            hit = theme.hit
            line = theme.line
            panel = theme.panel
            faint = theme.faint
        }

        func linear(_ key: KeyPath<Self, Color>) -> SIMD4<Float> {
            let color = self[keyPath: key].resolve(in: EnvironmentValues())
            return [color.linearRed, color.linearGreen, color.linearBlue, 1]
        }
    }

    static func texture(device: MTLDevice, scene: DemoScene, palette: Palette) throws -> MTLTexture {
        let track = scene.track
        return try texture(device: device, contours: scene.contours, muscles: track.shownMuscles,
                           oneSided: track.workingSide != nil, bilateral: track.bilateral ?? [], palette: palette)
    }

    /// Left and right limbs share one drawing. For one-sided exercises, leave
    /// working muscles neutral and clear their alpha. The shader then applies
    /// the accent only to the side doing the work.
    static func texture(device: MTLDevice, contours: [DemoContour], muscles: [String], oneSided: Bool = false,
                        bilateral: [String] = [], palette: Palette) throws -> MTLTexture {
        let width = 768, height = width*3
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width,
                                                            height: height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: desc),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width*4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let mask = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                   space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { throw DemoFailure.unavailable }
        let black = CGColor(gray: 0, alpha: 1), white = CGColor(gray: 1, alpha: 1)
        for (target, color) in [(context, UIColor(palette.raised).cgColor), (mask, black)] {
            // The first row of Metal texture memory is v=0 (the top of the
            // trunk). Quartz bitmap coordinates otherwise invert the three charts.
            target.translateBy(x: 0, y: CGFloat(height))
            target.scaleBy(x: CGFloat(width), y: -CGFloat(width))
            target.setFillColor(color)
            target.fill(CGRect(x: 0,y: 0,width: 1,height: 3))
            target.setLineJoin(.round)
        }
        for contour in contours {
            let active = muscles.contains(contour.muscle)
            let marked = active && oneSided && !bilateral.contains(contour.muscle)
            let points = contour.points.withUnsafeBytes { bytes in
                stride(from: 0, to: bytes.count - 7, by: 8).map { i in
                    CGPoint(x: CGFloat(bytes.loadUnaligned(fromByteOffset: i, as: Float.self)),
                            y: CGFloat(bytes.loadUnaligned(fromByteOffset: i + 4, as: Float.self)))
                }
            }
            let path = CGMutablePath()
            for shift in [-1,0,1] {
                path.addLines(between: points, transform: CGAffineTransform(translationX: CGFloat(shift), y: CGFloat(contour.row)))
                path.closeSubpath()
            }
            let fill = active && !marked ? palette.hit : palette.line
            let stroke = active && !marked ? palette.panel : palette.faint
            for (target, fill, stroke) in [(context, UIColor(fill).cgColor, UIColor(stroke).cgColor),
                                           (mask, marked ? white : black, black)] {
                target.setLineWidth(contour.stroke)
                target.setFillColor(fill)
                target.setStrokeColor(stroke)
                target.addPath(path)
                target.fillPath()
                target.addPath(path)
                target.strokePath()
            }
        }
        guard let bytes = context.data, let marks = mask.data else { throw DemoFailure.unavailable }
        // Store the marks as straight alpha. The colors stay unpremultiplied.
        for i in 0..<width*height {
            bytes.storeBytes(of: 255 - marks.load(fromByteOffset: i, as: UInt8.self), toByteOffset: i*4 + 3, as: UInt8.self)
        }
        texture.replace(region: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width*4)
        return texture
    }
}
