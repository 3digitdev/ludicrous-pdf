import AppKit

final class PageCanvas: NSView, NSTextInputClient {
  weak var engine: PDFEngine?
  var searchRects: [CGRect] = []
  var activeSearchRects: [CGRect] = []
  var image: NSImage?
  var pageSize = CGSize(width: 612, height: 792)
  var zoom: CGFloat = 1
  var interactionEnabled = false
  var input: ((Int32, CGPoint, Int32, Int32) -> Void)?
  var insert: ((String) -> Void)?
  private var tracking: NSTrackingArea?
  private var marked = NSAttributedString(string: "")
  private var lastMouse = CGPoint.zero
  override var isFlipped: Bool { true }
  override var acceptsFirstResponder: Bool { true }
  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityRole(.group)
    setAccessibilityLabel("PDF page")
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  var pageRect: NSRect {
    let size = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
    return NSRect(
      x: max(24, (bounds.width - size.width) / 2), y: max(24, (bounds.height - size.height) / 2),
      width: size.width, height: size.height)
  }
  func resize(in viewport: CGSize) {
    setFrameSize(
      CGSize(
        width: max(viewport.width, pageSize.width * zoom + 48),
        height: max(viewport.height, pageSize.height * zoom + 48)))
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
    guard let image else { return }
    let rect = pageRect
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.15)
    shadow.shadowBlurRadius = 7
    shadow.shadowOffset = NSSize(width: 0, height: 2)
    shadow.set()
    NSColor.white.setFill()
    rect.fill()
    NSGraphicsContext.restoreGraphicsState()
    image.draw(
      in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
      hints: [.interpolation: NSImageInterpolation.high])
    AppColors.highlight.setFill()
    for match in searchRects { rectForMatch(match).fill() }
    for match in activeSearchRects {
      let box = rectForMatch(match)
      AppColors.activeHighlight.setFill()
      box.fill()
      AppColors.highlightColor.setStroke()
      NSBezierPath(rect: box).stroke()
    }
  }
  func rectForMatch(_ unit: CGRect) -> CGRect {
    let page = pageRect
    return CGRect(
      x: page.minX + unit.minX * page.width, y: page.minY + unit.minY * page.height,
      width: unit.width * page.width, height: unit.height * page.height)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    tracking = NSTrackingArea(
      rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)
    addTrackingArea(tracking!)
  }
  private func flags(_ event: NSEvent) -> Int32 {
    var value: Int32 = 0
    if event.modifierFlags.contains(.shift) { value |= 1 }
    if event.modifierFlags.contains(.control) { value |= 2 }
    if event.modifierFlags.contains(.option) { value |= 4 }
    if event.modifierFlags.contains(.command) { value |= 8 }
    if event.type == .leftMouseDragged || event.type == .leftMouseDown { value |= 64 }
    return value
  }
  private func pointer(_ event: NSEvent, kind: Int32) {
    guard interactionEnabled else { return }
    let location = convert(event.locationInWindow, from: nil)
    let rect = pageRect
    guard rect.contains(location) || event.type == .leftMouseDragged else { return }
    lastMouse = location
    let point = CGPoint(
      x: (location.x - rect.minX) / rect.width, y: (location.y - rect.minY) / rect.height)
    input?(kind, point, 0, flags(event))
  }
  override func mouseDown(with event: NSEvent) {
    window?.makeFirstResponder(self)
    pointer(event, kind: event.clickCount > 1 ? 6 : 1)
  }
  override func mouseUp(with event: NSEvent) { pointer(event, kind: 2) }
  override func mouseMoved(with event: NSEvent) { pointer(event, kind: 0) }
  override func mouseDragged(with event: NSEvent) { pointer(event, kind: 0) }
  @objc func copy(_ sender: Any?) { engine?.edit(.copy) }
  @objc func cut(_ sender: Any?) { engine?.edit(.cut) }
  @objc func paste(_ sender: Any?) {
    if let text = NSPasteboard.general.string(forType: .string) { engine?.insert(text) }
  }
  override func selectAll(_ sender: Any?) { engine?.edit(.selectAll) }
  override func keyDown(with event: NSEvent) {
    guard interactionEnabled else { return }
    interpretKeyEvents([event])
  }
  override func doCommand(by selector: Selector) {
    let codes: [String: Int32] = [
      "deleteBackward:": 8, "deleteForward:": 46, "moveLeft:": 37, "moveRight:": 39, "moveUp:": 38,
      "moveDown:": 40, "moveToBeginningOfLine:": 36, "moveToEndOfLine:": 35, "insertTab:": 9,
      "insertBacktab:": 9, "insertNewline:": 13, "cancelOperation:": 27,
    ]
    guard let code = codes[NSStringFromSelector(selector)] else { return }
    input?(3, .zero, code, NSStringFromSelector(selector) == "insertBacktab:" ? 1 : 0)
    input?(4, .zero, code, 0)
  }
  func insertText(_ string: Any, replacementRange: NSRange) {
    let text = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
    marked = NSAttributedString(string: "")
    insert?(text)
  }
  func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
    marked = string as? NSAttributedString ?? NSAttributedString(string: string as? String ?? "")
  }
  func unmarkText() { marked = NSAttributedString(string: "") }
  func selectedRange() -> NSRange { NSRange(location: NSNotFound, length: 0) }
  func markedRange() -> NSRange {
    marked.length > 0
      ? NSRange(location: 0, length: marked.length) : NSRange(location: NSNotFound, length: 0)
  }
  func hasMarkedText() -> Bool { marked.length > 0 }
  func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?)
    -> NSAttributedString?
  { nil }
  func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }
  func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
    guard let window else { return .zero }
    return window.convertToScreen(
      convert(NSRect(origin: lastMouse, size: CGSize(width: 1, height: 20)), to: nil))
  }
  func characterIndex(for point: NSPoint) -> Int { NSNotFound }
}
