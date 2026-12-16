import AppKit

final class PageCanvas: NSView, NSTextInputClient, NSMenuItemValidation {
  weak var engine: PDFEngine?
  var searchRects: [CGRect] = []
  var activeSearchRects: [CGRect] = []
  var selectionRects: [CGRect] = []
  var marks: [(id: UUID, rects: [CGRect], linked: Bool, fill: Bool)] = []
  weak var pairReader: ReaderWindow?
  var hoveredLink: UUID? { didSet { needsDisplay = true } }
  private var actions: NSStackView?
  private var selecting = false
  private var actionID: UUID?
  var passage: TextPassage? { didSet { if passage == nil { dismissActions() } } }
  var hasPartner = false
  var editingState = PDFEditingState()
  var annotations: [PDFAnnotation] = []
  var selectedAnnotation: PDFAnnotation? { didSet { needsDisplay = true } }
  private var contextGeneration = 0
  private var controlClick = false
  func cancelContextMenu() { contextGeneration += 1 }
  var onAction: ((String) -> Void)?
  var canClosePDF: (() -> Bool)?
  var onActivate: (() -> Void)?
  var onPageActivate: ((Int) -> Void)?
  var activePage = 0 {
    didSet {
      if oldValue != activePage {
        dismissActions()
        marks = []; markerButtons = []
        pairReader?.linkTools.links = []
      }
    }
  }
  var pageFrames: [Int: CGRect] = [:]
  var pageImages: [Int: NSImage] = [:]
  var otherSearchRects: [Int: [CGRect]] = [:]
  func releaseImages() { image = nil; pageImages = [:]; needsDisplay = true }
  private var markerButtons: [(UUID, CGRect)] = []
  private var clickedMarker = false
  var image: NSImage? {
    didSet { needsDisplay = true; if image == nil { layer?.contents = nil } }
  }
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
    if let rect = pageFrames[activePage] { return rect }
    let size = CGSize(width: pageSize.width * zoom, height: pageSize.height * zoom)
    return NSRect(
      x: max(24, (bounds.width - size.width) / 2), y: max(24, (bounds.height - size.height) / 2),
      width: size.width, height: size.height)
  }
  func resize(in viewport: CGSize) {
    // Floating-point fit calculations must not create a fractional overflow,
    // toggle a scroller, and start another resize/render cycle.
    let width = pageSize.width * zoom + 48
    let height = pageSize.height * zoom + 48
    let size = CGSize(width: width <= viewport.width + 0.5 ? viewport.width : ceil(width),
      height: height <= viewport.height + 0.5 ? viewport.height : ceil(height))
    if frame.size != size { setFrameSize(size); needsDisplay = true }
  }
  override func draw(_ dirtyRect: NSRect) {
    NSColor.windowBackgroundColor.setFill()
    dirtyRect.fill()
    if pageFrames.isEmpty {
      drawPage(pageRect, image: image)
    } else {
      for (page, rect) in pageFrames where rect.intersects(dirtyRect) {
        drawPage(rect, image: page == activePage ? image : pageImages[page])
        AppColors.highlight.setFill()
        for unit in otherSearchRects[page] ?? [] {
          CGRect(x: rect.minX + unit.minX * rect.width, y: rect.minY + unit.minY * rect.height,
            width: unit.width * rect.width, height: unit.height * rect.height).fill()
        }
      }
    }
    guard image != nil else { return }
    drawOverlays()
  }
  private func drawPage(_ rect: CGRect, image: NSImage?) {
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.15)
    shadow.shadowBlurRadius = 7
    shadow.shadowOffset = NSSize(width: 0, height: 2)
    shadow.set()
    NSColor.white.setFill()
    rect.fill()
    NSGraphicsContext.restoreGraphicsState()
    image?.draw(
      in: rect, from: .zero, operation: .copy, fraction: 1, respectFlipped: true,
      hints: [.interpolation: NSImageInterpolation.high])
  }
  private func drawOverlays() {
    if let selectedAnnotation {
      AppColors.highlightColor.setStroke()
      for rect in selectedAnnotation.rects { NSBezierPath(rect: rectForMatch(rect).insetBy(dx: -1, dy: -1)).stroke() }
    }
    AppColors.highlight.setFill()
    for match in searchRects { rectForMatch(match).fill() }
    for match in activeSearchRects {
      let box = rectForMatch(match)
      AppColors.activeHighlight.setFill()
      box.fill()
      AppColors.highlightColor.setStroke()
      NSBezierPath(rect: box).stroke()
    }
    AppColors.activeHighlight.setFill()
    for r in selectionRects { rectForMatch(r).fill() }
    markerButtons = []
    for mark in marks {
      (mark.id == hoveredLink ? AppColors.activeHighlight : AppColors.highlight).setFill()
      if mark.fill { for r in mark.rects { rectForMatch(r).fill() } }
      if let first = mark.rects.first, !mark.linked || first.isEmpty {
        let r = rectForMatch(first)
        let button = CGRect(x: max(2, r.midX - 11), y: max(2, r.minY - 23), width: 22, height: 22)
        if markerButtons.contains(where: { $0.1.intersects(button) }) { continue }
        NSColor.windowBackgroundColor.setFill(); NSBezierPath(roundedRect: button, xRadius: 4, yRadius: 4).fill()
        NSImage(systemSymbolName: mark.linked ? "link" : "note.text", accessibilityDescription: "Annotation")?
          .withSymbolConfiguration(.init(paletteColors: [.labelColor]))?
          .draw(in: button.insetBy(dx: 2, dy: 2))
        markerButtons.append((mark.id, button))
      }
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
    if event.modifierFlags.contains(.control) { controlClick = true; rightMouseDown(with: event); return }
    dismissActions()
    cancelContextMenu()
    onActivate?()
    let location = convert(event.locationInWindow, from: nil)
    if let page = pageFrames.first(where: { $0.value.contains(location) })?.key { onPageActivate?(page) }
    window?.makeFirstResponder(self)
    let point = convert(event.locationInWindow, from: nil)
    selectedAnnotation = annotation(at: point)
    if let marker = markerButtons.first(where: { $0.1.contains(point) }) {
      clickedMarker = true
      onAction?("mark:" + marker.0.uuidString)
      return
    }
    if event.clickCount == 1, let mark = marks.first(where: {
      $0.linked && $0.rects.contains { rectForMatch($0).contains(point) }
    }) {
      clickedMarker = true
      if event.modifierFlags.contains(.command) { onAction?("mark:" + mark.id.uuidString) }
      else if let reader = pairReader, let target = reader.tandem?.destination(mark.id, from: reader) {
        actionID = mark.id
        showActions(["Jump to link (p.\(target.page + 1))", "Delete link"], at: point)
      }
      return
    }
    selecting = true
    pointer(event, kind: event.clickCount > 1 ? 6 : 1)
  }
  override func mouseUp(with event: NSEvent) {
    if controlClick { controlClick = false; return }
    if clickedMarker { clickedMarker = false; return }
    selecting = false
    pointer(event, kind: 2)
    updateActions()
  }
  func dismissActions() {
    actions?.removeFromSuperview()
    actions = nil
    actionID = nil
  }
  func updateActions() {
    guard hasPartner, !selecting, let reader = pairReader, reader.tandem?.activeReader === reader,
      reader.tandem?.hasPendingLink == false, let rect = selectionRects.last else { return }
    let box = rectForMatch(rect)
    dismissActions()
    showActions(["Tandem Link", "•••"], at: NSPoint(x: box.midX, y: box.maxY))
  }
  private func showActions(_ titles: [String], at point: NSPoint) {
    let stack = NSStackView()
    stack.spacing = 3
    stack.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 4, right: 5)
    stack.wantsLayer = true
    stack.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    stack.layer?.cornerRadius = 10
    stack.layer?.borderColor = NSColor.separatorColor.cgColor
    stack.layer?.borderWidth = 1
    for (index, title) in titles.enumerated() {
      let button = NSButton(title: title, target: self, action: #selector(chooseAction(_:)))
      button.tag = title == "Copy" ? 3 : index
      button.bezelStyle = .rounded
      stack.addArrangedSubview(button)
    }
    addSubview(stack)
    let size = stack.fittingSize
    let v = visibleRect
    let x = max(v.minX, min(point.x - size.width / 2, v.maxX - size.width))
    let y = point.y + size.height + 8 <= v.maxY ? point.y + 8 : point.y - size.height - 24
    stack.frame = NSRect(origin: NSPoint(x: x, y: max(v.minY, y)), size: size)
    actions = stack
  }
  @objc private func chooseAction(_ sender: NSButton) {
    let id = actionID, origin = actions?.frame.origin ?? .zero
    dismissActions()
    if let id {
      if sender.tag == 0 { onAction?("mark:" + id.uuidString) }
      else { pairReader?.tandem?.editMark(id: id, note: nil) }
    } else if sender.tag == 0 { onAction?("link") }
    else if sender.tag == 1 {
      showActions(["Tandem Link", "Copy", "Find in Other PDF"], at: origin)
    } else if sender.tag == 3 { copy(nil) }
    else if sender.tag == 2 { onAction?("searchOther") }
  }
  override func mouseMoved(with event: NSEvent) { pointer(event, kind: 0) }
  override func mouseDragged(with event: NSEvent) { pointer(event, kind: 0) }
  @objc func copy(_ sender: Any?) {
    if let text = passage?.text, !text.isEmpty, editingState.canCopyDocument {
      NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
    } else if selectedAnnotation?.hasNote == true { onAction?("copyAnnotationNote") }
    else if editingState.copyable { engine?.edit(.copy) }
  }
  private func annotation(at point: CGPoint) -> PDFAnnotation? {
    annotations.reversed().first { $0.rects.contains { rectForMatch($0).insetBy(dx: -2, dy: -2).contains(point) } }
  }
  override func rightMouseDown(with event: NSEvent) {
    onActivate?(); cancelContextMenu()
    let point = convert(event.locationInWindow, from: nil)
    if let page = pageFrames.first(where: { $0.value.contains(point) })?.key { onPageActivate?(page) }
    window?.makeFirstResponder(self)
    let generation = contextGeneration, page = activePage
    let hit = annotation(at: point)
    let show = { [weak self] in
      guard let self, contextGeneration == generation, activePage == page, window != nil, !isHiddenOrHasHiddenAncestor else { return }
      selectedAnnotation = hit
      if let menu = menu(for: event) { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
    let inText = passage != nil && selectionRects.contains { rectForMatch($0).insetBy(dx: -2, dy: -2).contains(point) }
    let inField = editingState.focusedText && rectForMatch(editingState.focus).contains(point)
    if inText || inField { show() }
    else {
      let rect = pageRect
      engine?.prepareContext(at: CGPoint(x: (point.x - rect.minX) / max(1, rect.width), y: (point.y - rect.minY) / max(1, rect.height)), completion: show)
    }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    onActivate?()
    let menu = NSMenu()
    menu.autoenablesItems = false
    func add(_ title: String, _ action: String, enabled: Bool = true, selector: Selector? = nil) {
      let item = NSMenuItem(title: title, action: selector ?? #selector(contextAction(_:)), keyEquivalent: "")
      item.target = self; item.representedObject = action; item.isEnabled = enabled && (selector == nil || validateMenuItem(item))
      menu.addItem(item)
    }
    let selected = passage?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    add(editingState.undoTitle, "undo", selector: #selector(undo(_:)))
    add(editingState.redoTitle, "redo", selector: #selector(redo(_:)))
    menu.addItem(.separator())
    add("Cut", "cut", selector: #selector(cut(_:)))
    add("Copy", "copy", selector: #selector(copy(_:)))
    add("Paste", "paste", selector: #selector(paste(_:)))
    add("Delete", "delete", selector: #selector(delete(_:)))
    menu.addItem(.separator())
    add("Select All", "selectAll", selector: #selector(selectAll(_:)))
    add("Deselect", "deselect", selector: #selector(clearTextSelection(_:)))
    add("Copy Page Text", "copyPage", enabled: editingState.canCopyDocument && editingState.loaded)
    menu.addItem(.separator())
    add("Highlight", "highlight", enabled: selected && editingState.canAnnotate)
    add("Add Note…", "note", enabled: selected && editingState.canAnnotate)
    if let annotation = selectedAnnotation {
      add("Copy Note Text", "copyAnnotationNote", enabled: annotation.hasNote)
      add("Edit Note…", "editAnnotation", enabled: annotation.editable)
      add("Delete Annotation", "deleteAnnotation", enabled: annotation.editable)
    }
    menu.addItem(.separator())
    add("Search This PDF", "searchThis", enabled: selected)
    add("Search in Browser", "searchBrowser", enabled: (selected && editingState.canCopyDocument) || editingState.copyable)
    if hasPartner {
      add("Search Other PDF", "searchOther", enabled: selected)
      add("Search Both PDFs", "searchBoth", enabled: selected)
      add("Link to Other PDF", "link", enabled: selected)
    }
    let point = convert(event.locationInWindow, from: nil)
    if let mark = marks.first(where: { $0.rects.contains { rectForMatch($0).insetBy(dx: -3, dy: -3).contains(point) } }) {
      menu.addItem(.separator())
      add(mark.linked ? "Follow Link" : "Edit Note…", "mark:" + mark.id.uuidString)
    }
    if canClosePDF?() == true {
      menu.addItem(.separator())
      add("Close PDF", "closePDF")
    }
    return menu
  }
  @objc private func contextAction(_ sender: NSMenuItem) {
    if let action = sender.representedObject as? String {
      if action == "copy" { copy(nil) } else { onAction?(action) }
    }
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    let selected = passage?.text.isEmpty == false
    switch item.action {
    case #selector(copy(_:)): return interactionEnabled && ((selected && editingState.canCopyDocument) || editingState.copyable || selectedAnnotation?.hasNote == true)
    case #selector(cut(_:)): return interactionEnabled && !selected && editingState.editable && editingState.copyable
    case #selector(paste(_:)), #selector(pasteAsPlainText(_:)): return interactionEnabled && !selected && editingState.editable && NSPasteboard.general.availableType(from: [.string]) != nil
    case #selector(delete(_:)): return interactionEnabled && (selectedAnnotation?.editable == true || (!selected && editingState.editable && editingState.formSelection))
    // The first frame can arrive before the worker publishes editingState.
    // Select All resolves the field or page on that worker after pending clicks.
    case #selector(selectAll(_:)): return interactionEnabled && image != nil
    case #selector(clearTextSelection(_:)): return selected || selectedAnnotation != nil || editingState.formSelection
    case #selector(undo(_:)): item.title = editingState.undoTitle; return interactionEnabled && editingState.canUndo
    case #selector(redo(_:)): item.title = editingState.redoTitle; return interactionEnabled && editingState.canRedo
    default: return false
    }
  }
  @objc func undo(_ sender: Any?) { engine?.edit(.undo) }
  @objc func redo(_ sender: Any?) { engine?.edit(.redo) }
  @objc func clearTextSelection(_ sender: Any?) { selectedAnnotation = nil; engine?.edit(.deselect) }
  @objc func delete(_ sender: Any?) {
    if selectedAnnotation?.editable == true { onAction?("deleteAnnotation") }
    else { engine?.edit(.deleteSelection) }
  }
  @objc func cut(_ sender: Any?) { if validateMenuItem(NSMenuItem(title: "", action: #selector(cut(_:)), keyEquivalent: "")) { engine?.edit(.cut) } }
  @objc func paste(_ sender: Any?) {
    if editingState.editable, passage == nil, let text = NSPasteboard.general.string(forType: .string) { engine?.insert(text) }
  }
  @objc func pasteAsPlainText(_ sender: Any?) { paste(sender) }
  override func selectAll(_ sender: Any?) { engine?.edit(.selectAll) }
  override func keyDown(with event: NSEvent) {
    guard interactionEnabled else { return }
    interpretKeyEvents([event])
  }
  override func doCommand(by selector: Selector) {
    let command = NSStringFromSelector(selector)
    if command == "cancelOperation:", passage != nil || selectedAnnotation != nil { clearTextSelection(nil); return }
    if ["deleteBackward:", "deleteForward:"].contains(command), selectedAnnotation?.editable == true {
      onAction?("deleteAnnotation"); return
    }
    if command == "deleteBackward:" {
      // PDFium handles Backspace as a character, unlike forward Delete.
      input?(5, .zero, 8, 0)
      return
    }
    let codes: [String: Int32] = [
      "moveToBeginningOfLineAndModifySelection:": 36, "moveToLeftEndOfLineAndModifySelection:": 36,
      "moveToEndOfLineAndModifySelection:": 35, "moveToRightEndOfLineAndModifySelection:": 35,
      "moveToLeftEndOfLine:": 36, "moveToRightEndOfLine:": 35,
      "moveLeftAndModifySelection:": 37, "moveRightAndModifySelection:": 39,
      "moveUpAndModifySelection:": 38, "moveDownAndModifySelection:": 40,
      "deleteForward:": 46, "moveLeft:": 37, "moveRight:": 39, "moveUp:": 38,
      "moveDown:": 40, "moveToBeginningOfLine:": 36, "moveToEndOfLine:": 35, "insertTab:": 9,
      "insertBacktab:": 9, "insertNewline:": 13, "cancelOperation:": 27,
    ]
    guard let code = codes[command] else { return }
    let shift = command == "insertBacktab:" || command.hasSuffix("AndModifySelection:")
    input?(3, .zero, code, shift ? 1 : 0)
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
