// Draws Resources/AppIcon.png (1024 px): a viewfinder over a blurred-colour
// card, the same idea as the screenshots Glint makes. Run with
// `swift scripts/make-icon.swift`, then scripts/make-icns.sh.
import AppKit
let size: CGFloat = 1024
let img = NSImage(size: NSSize(width: size, height: size))
img.lockFocus()
let ctx = NSGraphicsContext.current!.cgContext
let inset: CGFloat = 100
let rect = CGRect(x: inset, y: inset, width: size - inset * 2, height: size - inset * 2)
let squircle = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)
ctx.saveGState()
let shadow = NSShadow(); shadow.shadowBlurRadius = 24; shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35); shadow.set()
NSColor.black.setFill(); squircle.fill()
ctx.restoreGState()
squircle.addClip()
let g = NSGradient(colors: [NSColor(srgbRed: 0.98, green: 0.45, blue: 0.35, alpha: 1),
                            NSColor(srgbRed: 0.62, green: 0.30, blue: 0.95, alpha: 1),
                            NSColor(srgbRed: 0.15, green: 0.45, blue: 0.98, alpha: 1)])!
g.draw(in: rect, angle: -50)
// the "screenshot" card
let card = rect.insetBy(dx: 190, dy: 220).offsetBy(dx: 0, dy: -10)
ctx.saveGState()
let s2 = NSShadow(); s2.shadowBlurRadius = 40; s2.shadowOffset = NSSize(width: 0, height: -14)
s2.shadowColor = NSColor.black.withAlphaComponent(0.35); s2.set()
NSColor.white.withAlphaComponent(0.95).setFill()
NSBezierPath(roundedRect: card, xRadius: 34, yRadius: 34).fill()
ctx.restoreGState()
NSColor(srgbRed: 0.62, green: 0.30, blue: 0.95, alpha: 0.18).setFill()
NSBezierPath(roundedRect: CGRect(x: card.minX + 40, y: card.maxY - 90, width: card.width - 80, height: 36), xRadius: 18, yRadius: 18).fill()
NSBezierPath(roundedRect: CGRect(x: card.minX + 40, y: card.maxY - 150, width: card.width * 0.5, height: 36), xRadius: 18, yRadius: 18).fill()
// viewfinder corners
NSColor.white.setStroke()
let vf = rect.insetBy(dx: 120, dy: 120)
let L: CGFloat = 120
let p = NSBezierPath(); p.lineWidth = 44; p.lineCapStyle = .round; p.lineJoinStyle = .round
for (x, y, dx, dy) in [(vf.minX, vf.minY, 1.0, 1.0), (vf.maxX, vf.minY, -1.0, 1.0), (vf.minX, vf.maxY, 1.0, -1.0), (vf.maxX, vf.maxY, -1.0, -1.0)] {
  p.move(to: NSPoint(x: x + dx * L, y: y)); p.line(to: NSPoint(x: x, y: y)); p.line(to: NSPoint(x: x, y: y + dy * L))
}
p.stroke()
img.unlockFocus()
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "Resources/AppIcon.png"))
