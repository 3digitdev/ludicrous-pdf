import AppKit

// Build-time overlay only; the approved release artwork stays untouched.
let source = NSImage(contentsOfFile: CommandLine.arguments[1])!
let output = CommandLine.arguments[2]
let image = NSImage(size: NSSize(width: 1024, height: 1024))
image.lockFocus()
source.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.65)
shadow.shadowBlurRadius = 22
shadow.shadowOffset = NSSize(width: 0, height: -12)
shadow.set()
NSColor(calibratedWhite: 0.22, alpha: 1).setFill()
for x in [180, 768] {
  NSBezierPath(roundedRect: NSRect(x: x, y: 92, width: 76, height: 480), xRadius: 12, yRadius: 12).fill()
  NSBezierPath(roundedRect: NSRect(x: x - 36, y: 84, width: 148, height: 36), xRadius: 12, yRadius: 12).fill()
}
NSGraphicsContext.restoreGraphicsState()
for y in [218, 416] {
  let rail = NSBezierPath(roundedRect: NSRect(x: 65, y: y, width: 894, height: 130), xRadius: 12, yRadius: 12)
  NSGraphicsContext.saveGraphicsState()
  shadow.set()
  NSColor(calibratedWhite: 0.96, alpha: 1).setFill()
  rail.fill()
  NSGraphicsContext.restoreGraphicsState()
  NSGraphicsContext.saveGraphicsState()
  rail.addClip()
  NSColor(calibratedRed: 1, green: 0.36, blue: 0.035, alpha: 1).setFill()
  for x in stride(from: -100, to: 1100, by: 214) {
    let stripe = NSBezierPath()
    stripe.move(to: NSPoint(x: x, y: y))
    stripe.line(to: NSPoint(x: x + 108, y: y))
    stripe.line(to: NSPoint(x: x + 238, y: y + 130))
    stripe.line(to: NSPoint(x: x + 130, y: y + 130))
    stripe.close(); stripe.fill()
  }
  NSGraphicsContext.restoreGraphicsState()
  NSColor.white.withAlphaComponent(0.65).setStroke()
  rail.lineWidth = 4; rail.stroke()
  NSColor(calibratedWhite: 0.35, alpha: 1).setFill()
  for x in [218, 806] {
    NSBezierPath(ovalIn: NSRect(x: x - 7, y: y + 58, width: 14, height: 14)).fill()
  }
}
image.unlockFocus()
let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
try bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
