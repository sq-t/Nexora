import AppKit

let size = 1024
let bitmap = NSBitmapImageRep(
  bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
let context = NSGraphicsContext(bitmapImageRep: bitmap)!
NSGraphicsContext.current = context
let g = context.cgContext
func color(_ r: Int, _ g: Int, _ b: Int, _ a: Double = 1) -> CGColor {
  CGColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: a)
}
let ice = color(114, 229, 255)
let violet = color(152, 80, 255)
let indigo = color(100, 62, 253)
func gradient(_ colors: [CGColor], _ start: CGPoint, _ end: CGPoint) {
  let v = CGGradient(
    colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: nil)!
  g.drawLinearGradient(
    v, start: start, end: end, options: [.drawsAfterEndLocation, .drawsBeforeStartLocation])
}
let shape = CGPath(
  roundedRect: CGRect(x: 88, y: 88, width: 848, height: 848), cornerWidth: 193, cornerHeight: 193,
  transform: nil)
g.saveGState()
g.setShadow(offset: CGSize(width: 0, height: -9), blur: 18, color: color(4, 3, 16, 0.4))
g.addPath(shape)
g.fillPath()
g.restoreGState()
g.saveGState()
g.addPath(shape)
g.clip()
gradient(
  [color(45, 32, 85), color(11, 11, 27), color(15, 29, 54)], CGPoint(x: 80, y: 1024),
  CGPoint(x: 905, y: 50))
g.restoreGState()
g.addPath(shape)
g.setLineWidth(4)
g.setStrokeColor(color(180, 175, 255, 0.34))
g.strokePath()
func path(_ dx: CGFloat, _ dy: CGFloat) -> CGPath {
  let p = CGMutablePath()
  p.move(to: CGPoint(x: 286 + dx, y: 270))
  p.addLine(to: CGPoint(x: 286 + dx, y: 686 + dy))
  p.addCurve(
    to: CGPoint(x: 422 + dx * 0.4, y: 685 + dy), control1: CGPoint(x: 286 + dx, y: 806 + dy),
    control2: CGPoint(x: 368 + dx * 0.5, y: 793 + dy))
  p.addLine(to: CGPoint(x: 602 + dx * 0.4, y: 339 + dy))
  p.addCurve(
    to: CGPoint(x: 738 + dx, y: 338 + dy), control1: CGPoint(x: 656 + dx * 0.5, y: 231 + dy),
    control2: CGPoint(x: 738 + dx, y: 218 + dy))
  p.addLine(to: CGPoint(x: 738 + dx, y: 754))
  return p
}
for i in [-1, 1, 0] {
  g.saveGState()
  let p = path(CGFloat(i * 70), CGFloat(i * 48))
  g.setLineWidth(i == 0 ? 60 : 9)
  g.setLineCap(.round)
  g.addPath(p)
  g.setShadow(offset: .zero, blur: 32, color: violet)
  g.setStrokeColor(color(126, 74, 255, 0.55))
  g.strokePath()
  g.addPath(p)
  g.replacePathWithStrokedPath()
  g.clip()
  gradient([ice, indigo, violet, ice], CGPoint(x: 256, y: 256), CGPoint(x: 768, y: 768))
  g.restoreGState()
}
for (x, y, r) in [(286, 270, 63), (738, 754, 63), (216, 502, 22), (808, 522, 22), (512, 512, 45)] {
  let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
  g.setFillColor(x == 512 ? violet : ice)
  g.fillEllipse(in: rect)
  g.setFillColor(color(18, 15, 42))
  g.fillEllipse(in: rect.insetBy(dx: Double(r) * 0.38, dy: Double(r) * 0.38))
}
try bitmap.representation(using: .png, properties: [:])!.write(
  to: URL(fileURLWithPath: "build/Mark.png"))
