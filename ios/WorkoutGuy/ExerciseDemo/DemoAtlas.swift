import Metal
import SwiftUI

/// Project the shared body map onto the trunk, arm and leg charts exactly
/// as in exerciseTexture.ts. The back wraps across the horizontal seam.
enum DemoAtlas {
    private struct Chart {
        let row: Int
        let top, bottom, stroke: Double

        init(_ id: String) {
            if ["delt-", "biceps", "triceps", "forearm-"].contains(where: id.hasPrefix) {
                (row, top, bottom, stroke) = (1,31,106,0.0085)
            } else if ["adductors", "quads-", "hip-front", "hamstrings-", "glute", "calves-"].contains(where: id.hasPrefix) {
                (row, top, bottom, stroke) = (2,90,190,0.0062)
            } else {
                (row, top, bottom, stroke) = (0,24,106,0.0043)
            }
        }

        func longitude(_ x: Double, _ y: Double) -> Double {
            if row == 1 {
                let center = y < 74 ? min(25, 21.5 + (y-34)*0.14) : 27.1 + (y-74)*0.108
                return (x-center) * (y < 74 ? 0.255 : 0.3)
            }
            if row == 2 { return (x-10) * (0.145 + 0.055 * min(1,max(0,(y-119)/28))) }
            let radius = 20 - 4.7 * min(1,max(0,(y-52)/26))
            return asin(min(0.99,max(-0.99,x/radius)))
        }

        func path(_ c: [Double], back: Bool, side: Double) -> CGPath {
            let path = CGMutablePath()
            var x = c[0], y = c[1]
            for i in stride(from: 2, to: c.count, by: 4) {
                for step in 0..<16 {
                    let t = Double(step)/16
                    func sample(_ a: Double, _ b: Double, _ d: Double) -> Double {
                        (1-t)*(1-t)*a + 2*t*(1-t)*b + t*t*d
                    }
                    let u = sample(x,c[i],c[i+2]) - 50
                    var v = sample(y,c[i+1],c[i+3])
                    let angle = side * longitude(u,v)
                    if row == 0 && v > 57 { v = 57 + (v-57)*0.62 }
                    if back && row == 2 { v -= 12 * max(0,min(1,(v-90)/32,(150-v)/28)) }
                    let point = CGPoint(x: 0.5 + (back ? .pi-angle : angle)/(2 * .pi), y: (v-top)/(bottom-top))
                    if path.isEmpty { path.move(to: point) } else { path.addLine(to: point) }
                }
                x = c[i+2]
                y = c[i+3]
            }
            path.closeSubpath()
            return path
        }
    }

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
    }

    /// Midnight or Paper, for the appearance alone.
    static func texture(device: MTLDevice, muscles: [String], light: Bool) throws -> MTLTexture {
        try texture(device: device, muscles: muscles, palette: Palette(light ? .paper : .midnight))
    }

    static func texture(device: MTLDevice, muscles: [String], palette theme: Palette) throws -> MTLTexture {
        let width = 768, height = width*3
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width,
                                                            height: height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: desc),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width*4,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let url = Bundle.main.url(forResource: "body-map", withExtension: "json")
        else { throw DemoFailure.unavailable }
        let art = try JSONDecoder().decode(MuscleArt.self, from: Data(contentsOf: url))
        // The first row of Metal texture memory is v=0 (the top of the
        // trunk). Quartz bitmap coordinates otherwise invert the three charts.
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: CGFloat(width), y: -CGFloat(width))
        context.setFillColor(UIColor(theme.raised).cgColor)
        context.fill(CGRect(x: 0,y: 0,width: 1,height: 3))
        context.setLineJoin(.round)
        for active in [false,true] {
            context.setFillColor(UIColor(active ? theme.hit : theme.line).cgColor)
            context.setStrokeColor(UIColor(active ? theme.panel : theme.faint).cgColor)
            for shape in art.shapes where muscles.contains(shape.muscle) == active {
                guard shape.curve.count >= 6, shape.curve.count % 4 == 2 else { throw DemoFailure.unavailable }
                let chart = Chart(shape.id)
                context.saveGState()
                context.translateBy(x: 0, y: CGFloat(chart.row))
                context.clip(to: CGRect(x: 0,y: 0,width: 1,height: 1))
                context.setLineWidth(chart.stroke)
                for side in chart.row == 0 && shape.pair ? [1.0,-1.0] : [1.0] {
                    let path = chart.path(shape.curve, back: shape.view == "back", side: side)
                    for shift in [-1,0,1] {
                        context.saveGState()
                        context.translateBy(x: CGFloat(shift), y: 0)
                        context.addPath(path)
                        context.drawPath(using: .fillStroke)
                        context.restoreGState()
                    }
                }
                context.restoreGState()
            }
        }
        guard let bytes = context.data else { throw DemoFailure.unavailable }
        texture.replace(region: MTLRegionMake2D(0,0,width,height), mipmapLevel: 0, withBytes: bytes, bytesPerRow: width*4)
        return texture
    }
}
