// Genera el icono de la app:  swiftc -O -o /tmp/make_icon tools/make_icon.swift && /tmp/make_icon App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let size = 1024
let S = CGFloat(size)
let cs = CGColorSpace(name: CGColorSpace.displayP3)!
let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                    space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!

func color(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255,
                                         CGFloat(hex & 0xFF) / 255, a])!
}
func gradient(_ colors: [CGColor], _ locs: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locs)!
}

// Coordenadas con origen arriba-izquierda.
ctx.translateBy(x: 0, y: S)
ctx.scaleBy(x: 1, y: -1)

// 1. Fondo: degradado diagonal azul noche → casi negro.
ctx.drawLinearGradient(gradient([color(0x1B2350), color(0x0D1230), color(0x05060F)], [0, 0.55, 1]),
                       start: CGPoint(x: 0, y: 0), end: CGPoint(x: S, y: S), options: [])

// 2. Halo cálido detrás del play.
let center = CGPoint(x: S * 0.5, y: S * 0.5)
ctx.drawRadialGradient(gradient([color(0xFF7A55, 0.22), color(0xFF7A55, 0.0)], [0, 1]),
                       startCenter: center, startRadius: 0, endCenter: center, endRadius: S * 0.40, options: [])

// 3. Anillo de progreso: pista tenue completa + tramo brillante con cabezal.
let ringR = S * 0.355
let lineW = S * 0.024
ctx.setStrokeColor(color(0xFFFFFF, 0.08))
ctx.setLineWidth(lineW)
ctx.strokeEllipse(in: CGRect(x: center.x - ringR, y: center.y - ringR, width: ringR * 2, height: ringR * 2))

let a0 = -CGFloat.pi / 2              // arriba
let a1 = a0 + CGFloat.pi * 2 * 0.68   // 68 % de progreso
ctx.saveGState()
let ring = CGMutablePath()
ring.addArc(center: center, radius: ringR, startAngle: a0, endAngle: a1, clockwise: false)
ctx.addPath(ring.copy(strokingWithWidth: lineW, lineCap: .round, lineJoin: .round, miterLimit: 1))
ctx.clip()
ctx.drawLinearGradient(gradient([color(0xFF5E62), color(0xFF9F43), color(0xFFD27A)], [0, 0.5, 1]),
                       start: CGPoint(x: S * 0.85, y: S * 0.2), end: CGPoint(x: S * 0.15, y: S * 0.6), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
ctx.restoreGState()

let dot = CGPoint(x: center.x + ringR * cos(a1), y: center.y + ringR * sin(a1))
ctx.setFillColor(color(0xFFF1D6))
ctx.setShadow(offset: .zero, blur: S * 0.035, color: color(0xFFB050, 1))
let dr = S * 0.03
ctx.fillEllipse(in: CGRect(x: dot.x - dr, y: dot.y - dr, width: dr * 2, height: dr * 2))
ctx.setShadow(offset: .zero, blur: 0, color: nil)

// 4. Triángulo de play con esquinas redondeadas (ligeramente desplazado a la derecha, centrado ópticamente).
func roundedTriangle(_ p: [CGPoint], radius: CGFloat) -> CGPath {
    let path = CGMutablePath()
    let mid = CGPoint(x: (p[2].x + p[0].x) / 2, y: (p[2].y + p[0].y) / 2)
    path.move(to: mid)
    for i in 0..<3 {
        path.addArc(tangent1End: p[i], tangent2End: p[(i + 1) % 3], radius: radius)
    }
    path.closeSubpath()
    return path
}
let h = S * 0.39
let w = h * 0.93
let cx = center.x + w * 0.10
let tri = roundedTriangle([CGPoint(x: cx - w / 2, y: center.y - h / 2),
                           CGPoint(x: cx + w / 2, y: center.y),
                           CGPoint(x: cx - w / 2, y: center.y + h / 2)], radius: S * 0.045)

// Sombra suave.
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: S * 0.025), blur: S * 0.06, color: color(0x000000, 0.55))
ctx.addPath(tri)
ctx.setFillColor(color(0xFF7A45))
ctx.fillPath()
ctx.restoreGState()

// Relleno con degradado ámbar → coral.
ctx.saveGState()
ctx.addPath(tri)
ctx.clip()
ctx.drawLinearGradient(gradient([color(0xFFD27A), color(0xFF9F43), color(0xFF5E62)], [0, 0.5, 1]),
                       start: CGPoint(x: cx - w / 2, y: center.y - h / 2),
                       end: CGPoint(x: cx + w / 2, y: center.y + h / 2), options: [])
// Brillo superior sutil.
ctx.drawLinearGradient(gradient([color(0xFFFFFF, 0.28), color(0xFFFFFF, 0)], [0, 1]),
                       start: CGPoint(x: cx, y: center.y - h / 2), end: CGPoint(x: cx, y: center.y), options: [])
ctx.restoreGState()

// Guardar PNG.
let out = URL(fileURLWithPath: CommandLine.arguments[1])
let image = ctx.makeImage()!
let dest = CGImageDestinationCreateWithURL(out as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(dest, image, nil)
CGImageDestinationFinalize(dest)
print("ok \(out.path)")
