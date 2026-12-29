// Dessine l'icône de l'app (1024 × 1024) : une gomme qui efface. Usage : icon <fichier.png>
import AppKit

let side = 1024
let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: image)
func color(_ hex: Int) -> NSColor {
    NSColor(red: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}
// Fond arrondi, aux marges des icônes de macOS
let ground = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185)
NSGradient(starting: color(0x0b4fb3), ending: color(0x3f9bff))!.draw(in: ground, angle: 90)
ground.addClip()
// Trait à moitié effacé
color(0xffffff).withAlphaComponent(0.35).setFill()
NSBezierPath(roundedRect: NSRect(x: 180, y: 262, width: 664, height: 44), xRadius: 22, yRadius: 22).fill()
color(0xffffff).setFill()
NSBezierPath(roundedRect: NSRect(x: 180, y: 262, width: 210, height: 44), xRadius: 22, yRadius: 22).fill()
// Gomme inclinée, posée sur le trait
let turn = NSAffineTransform()
turn.translateX(by: 560, yBy: 545)
turn.rotate(byDegrees: 42)
turn.concat()
let body = NSBezierPath(roundedRect: NSRect(x: -270, y: -135, width: 540, height: 270), xRadius: 58, yRadius: 58)
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
shadow.shadowBlurRadius = 40
shadow.shadowOffset = NSSize(width: 0, height: -22)
shadow.set()
color(0xffffff).setFill()
body.fill()
NSGraphicsContext.restoreGraphicsState()
body.addClip()
color(0xff7a8a).setFill()
NSRect(x: -270, y: -135, width: 215, height: 270).fill()
color(0xe85a6c).setFill()
NSRect(x: -270, y: -135, width: 215, height: 60).fill()
color(0xd9e4f2).setFill()
NSRect(x: -55, y: -135, width: 325, height: 60).fill()
try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
