import AppKit

private final class LinkHandle: NSButton {
  private(set) var preferredOrigin: NSPoint?
  override func mouseDown(with event: NSEvent) {
    guard let window, let parent = superview else { return }
    let start = event.locationInWindow, original = frame.origin
    var moved = false
    while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
      if next.type == .leftMouseUp {
        if !moved { performClick(nil) }
        break
      }
      let dx = next.locationInWindow.x - start.x, dy = next.locationInWindow.y - start.y
      guard moved || hypot(dx, dy) > 3 else { continue }
      moved = true
      setFrameOrigin(NSPoint(x: max(0, min(parent.bounds.width - bounds.width, original.x + dx)),
                             y: max(0, min(parent.bounds.height - bounds.height, original.y + dy))))
      preferredOrigin = frame.origin
    }
  }
}

final class TandemTools: NSView, NSMenuDelegate {
  weak var reader: ReaderWindow?
  private let handle = LinkHandle()
  private let connect = NSButton()
  private let fallback = NSTextField(labelWithString: "Passage changed. Showing the saved page.")
  var links: [UUID] = [] { didSet { handle.isHidden = links.isEmpty } }
  override init(frame: NSRect) {
    super.init(frame: frame)
    handle.image = NSImage(systemSymbolName: "link.circle.fill", accessibilityDescription: "Page Links")
    handle.imageScaling = .scaleProportionallyUpOrDown
    handle.toolTip = "Page Links • Drag to move"
    handle.target = self
    handle.action = #selector(listLinks)
    handle.bezelStyle = .regularSquare
    handle.wantsLayer = true
    handle.layer?.cornerRadius = 12
    handle.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    handle.isBordered = false
    connect.target = self
    connect.action = #selector(finish)
    connect.controlSize = .large
    connect.isBordered = false
    connect.wantsLayer = true
    connect.layer?.backgroundColor = NSColor.black.cgColor
    connect.layer?.borderColor = NSColor.white.cgColor
    connect.layer?.borderWidth = 2
    connect.contentTintColor = .white
    connect.font = .systemFont(ofSize: 16, weight: .semibold)
    fallback.drawsBackground = true
    fallback.backgroundColor = .windowBackgroundColor
    for view in [handle, connect, fallback] as [NSView] { view.isHidden = true; addSubview(view) }
  }
  required init?(coder: NSCoder) { fatalError() }
  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    return hit === self ? nil : hit
  }
  override func layout() {
    super.layout()
    let x = max(0, bounds.width - 48), y = max(0, bounds.height - 48)
    // A temporary resize should not overwrite the position chosen by dragging.
    let origin = handle.preferredOrigin ?? NSPoint(x: max(0, x - 16), y: max(0, y - 16))
    handle.frame = NSRect(x: min(x, origin.x), y: min(y, origin.y), width: 48, height: 48)
    // The system bezel drew a 28-point pill inside its 48-point frame.
    connect.frame = NSRect(x: max(0, bounds.width - 238), y: 22, width: 218, height: 56)
    connect.layer?.cornerRadius = connect.bounds.height / 2
    fallback.sizeToFit()
    fallback.setFrameOrigin(NSPoint(x: 12, y: y))
  }
  func showFallback() {
    fallback.isHidden = false
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.fallback.isHidden = true }
  }
  func update(linking: Bool) {
    connect.isHidden = !linking
    if linking { connect.title = reader?.selectedPassage == nil ? "Link to This Page" : "Link to Selected Text" }
  }
  @objc private func finish() {
    guard let reader, let session = reader.tandem else { return }
    session.activate(reader)
    session.finishLink()
  }
  @objc private func listLinks() {
    guard let reader, let session = reader.tandem else { return }
    session.activate(reader)
    let menu = NSMenu()
    menu.delegate = self
    let ids = Set(links)
    let document = session.workspace.documents[session.index(of: reader)].id
    for mark in session.workspace.marks where ids.contains(mark.id) {
      guard let target = mark.target else { continue }
      let (here, there) = mark.source.document == document ? (mark.source, target) : (target, mark.source)
      let excerpt = (here.quote.isEmpty ? there.quote : here.quote).prefix(45).replacingOccurrences(of: "\n", with: " ")
      let item = menu.addItem(withTitle: (excerpt.isEmpty ? "Page link" : excerpt) + "  →  p. \(there.page + 1)", action: #selector(jump(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = mark.id
    }
    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: handle)
    reader.canvas.hoveredLink = nil
  }
  func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
    reader?.canvas.hoveredLink = item?.representedObject as? UUID
  }
  @objc private func jump(_ sender: NSMenuItem) { reader?.tandem?.showMark(sender.representedObject as? UUID) }
}
