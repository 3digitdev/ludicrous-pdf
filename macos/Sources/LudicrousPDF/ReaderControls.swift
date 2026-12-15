import AppKit

final class SearchResultCell: NSTableCellView {
  let pageLabel = NSTextField(labelWithString: "")
  let contextLabel = NSTextField(wrappingLabelWithString: "")
  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    pageLabel.font = .systemFont(ofSize: 13, weight: .medium)
    contextLabel.font = .systemFont(ofSize: 11)
    contextLabel.maximumNumberOfLines = 2
    contextLabel.lineBreakMode = .byTruncatingTail
    for label in [pageLabel, contextLabel] {
      label.translatesAutoresizingMaskIntoConstraints = false
      addSubview(label)
    }
    textField = pageLabel
    NSLayoutConstraint.activate([
      pageLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),
      pageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
      pageLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
      contextLabel.topAnchor.constraint(equalTo: pageLabel.bottomAnchor, constant: 4),
      contextLabel.leadingAnchor.constraint(equalTo: pageLabel.leadingAnchor),
      contextLabel.trailingAnchor.constraint(equalTo: pageLabel.trailingAnchor),
      contextLabel.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -7),
    ])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

final class ReaderAppWindow: NSWindow, NSDraggingDestination {
  var onDropPDFs: (([URL]) -> Void)?
  private func droppedPDFs(_ pasteboard: NSPasteboard) -> [URL] {
    let urls = pasteboard.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    return urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "pdf" }
  }
  func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
    onDropPDFs != nil && !droppedPDFs(sender.draggingPasteboard).isEmpty ? .copy : []
  }
  func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
    onDropPDFs != nil && !droppedPDFs(sender.draggingPasteboard).isEmpty
  }
  func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
    acceptPDFDrop(from: sender.draggingPasteboard)
  }
  func acceptPDFDrop(from pasteboard: NSPasteboard) -> Bool {
    let urls = droppedPDFs(pasteboard)
    guard !urls.isEmpty, let onDropPDFs else { return false }
    onDropPDFs(urls)
    return true
  }
  func wantsPeriodicDraggingUpdates() -> Bool { false }
  var onMouseDown: ((NSEvent) -> Void)?
  var onEscape: (() -> Bool)?
  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown, event.keyCode == 53, onEscape?() == true { return }
    if event.type == .leftMouseDown || event.type == .rightMouseDown {
      onMouseDown?(event)
    }
    super.sendEvent(event)
  }
}

final class ReaderSurface: NSView {
  var onHover: ((Bool) -> Void)?
  var onAppearanceChanged: (() -> Void)?
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    onAppearanceChanged?()
  }
  private var hoverTracking: NSTrackingArea?
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverTracking { removeTrackingArea(hoverTracking) }
    let area = NSTrackingArea(
      rect: .zero,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
      owner: self)
    addTrackingArea(area)
    hoverTracking = area
  }
  override func mouseEntered(with event: NSEvent) { onHover?(true) }
  override func mouseMoved(with event: NSEvent) { onHover?(true) }
  override func mouseExited(with event: NSEvent) { onHover?(false) }
}
