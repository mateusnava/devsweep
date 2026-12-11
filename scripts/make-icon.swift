// Draws the app icon as a 1024x1024 PNG: swift scripts/make-icon.swift out.png
import AppKit

let size: CGFloat = 1024
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"

let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
    // macOS icon grid: an 824pt rounded square centered in the canvas
    let rect = NSRect(x: 100, y: 100, width: 824, height: 824)
    let shape = NSBezierPath(roundedRect: rect, xRadius: 185, yRadius: 185)

    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowOffset = NSSize(width: 0, height: -12)
    shadow.shadowBlurRadius = 24
    shadow.set()
    NSColor.black.setFill()
    shape.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGradient(colors: [
        NSColor(srgbRed: 0.10, green: 0.42, blue: 0.95, alpha: 1),
        NSColor(srgbRed: 0.18, green: 0.80, blue: 0.78, alpha: 1),
    ])!.draw(in: shape, angle: -90)

    func symbol(_ name: String, pointSize: CGFloat, at center: NSPoint, alpha: CGFloat = 1) {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(.init(paletteColors: [NSColor.white.withAlphaComponent(alpha)]))
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return }
        let s = img.size
        img.draw(in: NSRect(x: center.x - s.width / 2, y: center.y - s.height / 2, width: s.width, height: s.height))
    }

    symbol("internaldrive.fill", pointSize: 330, at: NSPoint(x: 512, y: 470))
    symbol("sparkles", pointSize: 190, at: NSPoint(x: 700, y: 700), alpha: 0.95)
    return true
}

guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
      let png = rep.representation(using: .png, properties: [:]) else { fatalError("Could not render the icon") }
try png.write(to: URL(fileURLWithPath: out))
