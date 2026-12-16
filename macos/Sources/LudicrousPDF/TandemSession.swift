import AppKit
import UniformTypeIdentifiers

struct TandemSearchRow {
  let document: Int
  let name: String
  let hit: SearchHit
  var key: String { "\(document):\(hit.page):\(hit.start)" }
}

final class TandemPane: NSView {
  let reader: ReaderWindow
  private let header = NSView()
  private let content: NSView
  private let title = NSTextField(labelWithString: "")
  private let page = NSTextField(string: "1")
  private let count = NSTextField(labelWithString: "")
  private let collapse = NSButton()
  weak var session: TandemSession?
  init(reader: ReaderWindow) {
    self.reader = reader
    content = reader.takeContent()
    super.init(frame: NSRect(x: 0, y: 0, width: 550, height: 700))
    wantsLayer = true
    addSubview(content); addSubview(header)
    content.autoresizingMask = [.width, .height]
    title.lineBreakMode = .byTruncatingMiddle
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    page.alignment = .center; page.isBezeled = false; page.drawsBackground = false
    page.target = self; page.action = #selector(enteredPage)
    page.setAccessibilityLabel("Page number")
    page.widthAnchor.constraint(equalToConstant: 46).isActive = true
    count.font = .systemFont(ofSize: 11); count.textColor = .secondaryLabelColor
    func button(_ symbol: String, _ name: String, _ action: Selector) -> NSButton {
      let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: name)!, target: self, action: action)
      b.isBordered = false; b.toolTip = name
      b.widthAnchor.constraint(equalToConstant: 28).isActive = true
      return b
    }
    collapse.isBordered = false
    collapse.target = self
    collapse.action = #selector(togglePane)
    header.addSubview(collapse)
    let stack = NSStackView(views: [title,
      button("chevron.left", "Previous Page", #selector(previous)), page, count,
      button("chevron.right", "Next Page", #selector(next))])
    stack.spacing = 5; stack.translatesAutoresizingMaskIntoConstraints = false
    header.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: header.centerXAnchor),
      stack.widthAnchor.constraint(lessThanOrEqualTo: header.widthAnchor, constant: -84),
      stack.centerYAnchor.constraint(equalTo: header.centerYAnchor),
    ])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  override func layout() {
    super.layout()
    collapse.frame = NSRect(x: 6, y: 3, width: 32, height: 32)
    header.frame = NSRect(x: 0, y: max(0, bounds.height - 38), width: bounds.width, height: 38)
    content.frame = NSRect(x: 0, y: 0, width: bounds.width, height: max(0, bounds.height - 38))
  }
  func update(active: Bool, linking: Bool) {
    header.isHidden = reader.info == nil
    collapse.isHidden = session?.isSettingUp == true
    title.stringValue = reader.info?.url.lastPathComponent ?? ""
    title.font = AppSettings.shared.font(offset: 2, weight: active ? .semibold : .regular)
    title.toolTip = title.stringValue
    page.font = AppSettings.shared.font(offset: 3)
    count.font = AppSettings.shared.font()
    if page.currentEditor() == nil { page.stringValue = String(reader.currentPage + 1) }
    count.stringValue = "of \(reader.info?.pages ?? 0)"
    let expanded = session?.collapsed != nil
    collapse.image = NSImage(systemSymbolName: expanded ? "rectangle.split.2x1" : "arrow.down.right.and.arrow.up.left", accessibilityDescription: nil)
    collapse.toolTip = expanded ? "Show Both Panes" : "Collapse This Pane"
    collapse.setAccessibilityLabel(collapse.toolTip!)
    layer?.borderWidth = linking ? 5 : active ? 3 : 0
    layer?.borderColor = AppColors.highlightColor.cgColor
  }
  func finishPageEditing(outside point: CGPoint) {
    guard page.currentEditor() != nil, !page.convert(page.bounds, to: nil).contains(point) else { return }
    enteredPage()
    page.stringValue = String(reader.currentPage + 1)
    reader.presentationWindow?.makeFirstResponder(reader.canvas)
  }
  @objc private func enteredPage() {
    session?.activate(reader)
    if let number = Int(page.stringValue) { reader.go(to: number - 1) }
    page.stringValue = String(reader.currentPage + 1)
    reader.presentationWindow?.makeFirstResponder(reader.canvas)
    update(active: true, linking: session?.hasPendingLink == true)
  }
  @objc private func previous() { session?.activate(reader); reader.previousPage() }
  @objc private func next() { session?.activate(reader); reader.nextPage() }
  @objc private func togglePane() {
    guard let session else { return }
    session.collapse(session.collapsed == nil ? session.index(of: reader) : nil)
  }
}

final class TandemSession {
  let readers: [ReaderWindow]
  private(set) var workspace: TandemWorkspace
  private(set) var activeIndex = 0
  var activeReader: ReaderWindow { readers[activeIndex] }
  var onEnd: (() -> Void)?
  var onFramesReady: (() -> Void)?
  var totalSearchMatches: Int { searchRows.count }
  var searchResultRows: [TandemSearchRow] { searchRows }
  var framesAreReady: Bool {
    readers.contains(where: { $0.presentationVisible }) && readers.allSatisfy { !$0.presentationVisible || $0.activeFrameReady }
  }
  private var panes: [TandemPane] = []
  private var root: NSSplitView?
  private var changingLayout = false
  private var closing = false
  private var saveWork: DispatchWorkItem?
  private var pendingLink: PassageAnchor?
  var hasPendingLink: Bool { pendingLink != nil }
  private var backStack: [(Int, TandemPosition)] = []
  private(set) var collapsed: Int?
  private var dividerFraction: CGFloat = 0.5
  private var searchGeneration = 0
  private var searchUpdates: [Int: SearchUpdate] = [:]
  private var searchTargets: [Int] = []
  private weak var searchPanel: ReaderWindow?
  private weak var searchRequest: ReaderWindow?
  private var searchQuery = ""
  private var searchCase = false
  private var searchScope = 0
  private var searchRows: [TandemSearchRow] = []
  private var searchNavigated = false
  private var inspector: TandemInspector?
  private let store: TandemStore
  var workspaceFile: URL?
  private var exporting = false
  var isExporting: Bool { exporting }
  private var exportSnapshot: TandemWorkspace?
  private var searchVisible = false
  private var hostSuspended = false
  init(workspace: TandemWorkspace, primary: ReaderWindow, secondary: ReaderWindow, store: TandemStore = .shared) {
    self.workspace = workspace; self.store = store; readers = [primary, secondary]

    for reader in readers { reader.configureTandem(self) }
    secondary.window?.tabbingMode = .disallowed
    secondary.setPresentationVisible(false)
    if isSettingUp {
      for reader in readers {
        reader.tandemReady = { [weak self] in self?.finishSetupIfReady() }
      }
    } else {
      secondary.tandemReady = { [weak self] in self?.start() }
    }
  }
  var isSettingUp: Bool { workspace.documents.isEmpty }
  func choosePDF(in reader: ReaderWindow) {
    guard isSettingUp, !closing, let window = reader.presentationWindow,
      let empty = reader.info == nil ? reader : readers.first(where: { $0.info == nil }),
      !empty.isOpening, window.attachedSheet == nil else { return }
    activate(empty)
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf]
    panel.allowsMultipleSelection = false
    panel.message = index(of: empty) == 0 ? "Choose the left PDF." : "Choose the right PDF."
    panel.beginSheetModal(for: window) { [weak self, weak empty] result in
      guard let self, let empty, result == .OK, let url = panel.url,
        !closing, empty.tandem === self, empty.info == nil, !empty.isOpening else { return }
      let other = readers[1 - index(of: empty)]
      if (other.info?.url ?? other.openingURL)?.standardizedFileURL == url.standardizedFileURL {
        empty.showError("Choose a different PDF for the other pane.")
        return
      }
      empty.open(url)
    }
  }
  private func finishSetupIfReady() {
    updateHeaders()
    let urls = readers.compactMap { $0.info?.url }
    guard isSettingUp, !closing, urls.count == 2 else { return }
    TandemStore.io.async { [weak self] in
      do {
        let documents = try urls.map { try TandemDocument.capture($0) }
        DispatchQueue.main.async { [weak self] in
          guard let self, !closing, readers.allSatisfy({ $0.tandem === self }) else { return }
          workspace.documents = documents
          workspace.title = String(documents.map(\.name).joined(separator: " + ").prefix(500))
          for reader in readers {
            reader.tandemReady = nil
            reader.updatePairControls()
          }
          updateHeaders()
          saveNow()
        }
      } catch {
        DispatchQueue.main.async { [weak self] in
          guard let self, !closing else { return }
          openIndependently()
          activeReader.showError(error.localizedDescription)
        }
      }
    }
  }
  func start() {
    guard readers.allSatisfy({ $0.info != nil }) else { return }
    readers[1].tandemReady = nil
    applyLayout(workspace.layout, restoring: true)
    saveNow()
  }
  func index(of reader: ReaderWindow) -> Int { readers.firstIndex { $0 === reader } ?? 0 }
  func activate(at point: NSPoint, window: NSWindow) {
    guard !changingLayout else { return }
    for pane in panes where !pane.isHidden { pane.finishPageEditing(outside: point) }
    if workspace.layout == .windows {
      if let i = readers.firstIndex(where: { $0.window === window }) { activate(readers[i]) }
    } else if let pane = panes.first(where: { $0.convert($0.bounds, to: nil).contains(point) && !$0.isHidden }) {
      activate(pane.reader)
    }
  }
  func activate(_ reader: ReaderWindow) {
    guard !changingLayout, readers.contains(where: { $0 === reader }) else { return }
    let index = index(of: reader)
    guard activeIndex != index else { updateHeaders(); return }
    activeReader.canvas.dismissActions()
    capturePositions()
    activeIndex = index
    if collapsed == index { collapse(nil) }
    updateHeaders(); scheduleSave()
  }
  func collapse(_ index: Int?) {
    guard !isSettingUp, let root, panes.count == 2, index != collapsed else { return }
    if collapsed == nil { dividerFraction = panes[workspace.leftIndex].frame.width / max(1, root.bounds.width) }
    collapsed = index
    if let index { activeIndex = 1 - index }
    for i in panes.indices { panes[i].isHidden = i == index }
    root.adjustSubviews()
    if index == nil { root.setPosition(root.bounds.width * dividerFraction, ofDividerAt: 0) }
    hostVisibilityChanged()
    for i in panes.indices where i != index { readers[i].resumeAfterLayout() }
    activeReader.presentationWindow?.makeFirstResponder(activeReader.canvas)
    updateHeaders()
  }
  func switchPDF() {
    activate(readers[1 - activeIndex])
    activeReader.presentationWindow?.makeKeyAndOrderFront(nil)
    activeReader.presentationWindow?.makeFirstResponder(activeReader.canvas)
  }
  func placeOnLeft(_ document: UUID) {
    guard !isSettingUp, !changingLayout, !closing, !exporting,
      workspace.documents[workspace.leftIndex].id != document else { return }
    workspace.leftDocumentID = document
    applyLayout(workspace.layout)
  }
  func applyLayout(_ layout: TandemLayout, restoring: Bool = false) {
    guard !changingLayout, !closing, !exporting else { return }
    if !restoring { capturePositions() }
    let saved = workspace.positions
    changingLayout = true
    for reader in readers { reader.setPresentationVisible(false); reader.restoreContent(); reader.embeddedHost = nil }
    root?.removeFromSuperview(); root = nil; panes = []
    collapsed = nil
    workspace.layout = layout
    readers[0].window?.minSize = CGSize(width: 960, height: 580)
    if layout == .windows {
      if let screen = readers[0].window?.screen ?? NSScreen.main {
        let frame = screen.visibleFrame
        for i in 0..<2 {
          readers[i].window?.minSize = CGSize(width: 480, height: 480)
          readers[i].window?.setFrame(NSRect(x: frame.minX + (i == workspace.leftIndex ? 0 : frame.width / 2),
            y: frame.minY, width: frame.width / 2, height: frame.height), display: true)
          readers[i].window?.makeKeyAndOrderFront(nil)
        }
      }
    } else {
      readers[1].window?.orderOut(nil)
      readers[1].embeddedHost = readers[0]
      guard let window = readers[0].window, let content = window.contentView else { changingLayout = false; return }
      if !window.styleMask.contains(.fullScreen), let screen = window.screen ?? NSScreen.main { window.setFrame(screen.visibleFrame, display: true) }
      let split = NSSplitView(); split.isVertical = true; split.dividerStyle = .thick
      split.translatesAutoresizingMaskIntoConstraints = false
      panes = readers.map { TandemPane(reader: $0) }
      let left = workspace.leftIndex
      for pane in [panes[left], panes[1 - left]] {
        pane.session = self
        split.addArrangedSubview(pane)
      }
      content.addSubview(split)
      let guide = window.contentLayoutGuide as! NSLayoutGuide
      NSLayoutConstraint.activate([
        split.topAnchor.constraint(equalTo: guide.topAnchor), split.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        split.leadingAnchor.constraint(equalTo: content.leadingAnchor), split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      ])
      root = split
      content.layoutSubtreeIfNeeded(); split.adjustSubviews()
      if layout == .split { split.setPosition(split.bounds.width / 2, ofDividerAt: 0) }
      readers[0].window?.makeKeyAndOrderFront(nil)
      if let window = readers[0].window { window.tabGroup?.selectedWindow = window }
    }
    changingLayout = false
    if layout == .windows, let key = NSApp.keyWindow, let index = readers.firstIndex(where: { $0.window === key }) { activeIndex = index }
    for i in 0..<2 where readers[i].info != nil { readers[i].restorePosition(saved[i]) }
    hostVisibilityChanged()
    updateHeaders(); scheduleSave()
  }
  func hostVisibilityChanged() {
    guard !changingLayout, !closing else { return }
    var anyVisible = false
    for i in 0..<2 {
      let window = workspace.layout == .windows ? readers[i].window : readers[0].window
      let selected = window?.tabGroup.map { $0.selectedWindow === window } ?? true
      let visible = window?.isVisible == true && window?.isMiniaturized != true && selected
        && collapsed != i
      readers[i].setPresentationVisible(visible)
      anyVisible = anyVisible || visible
    }
    if !anyVisible, !hostSuspended {
      hostSuspended = true
      for reader in readers { reader.stopScopedSearch() }
      searchGeneration += 1
    } else if anyVisible, hostSuspended {
      hostSuspended = false
      if !searchQuery.isEmpty, !searchFinished, let panel = searchPanel {
        search(query: searchQuery, matchCase: searchCase, scope: scopeForPanel(panel), panel: panel)
      }
    }
  }
  func updateHeaders() {
    for (i, pane) in panes.enumerated() { pane.update(active: i == activeIndex, linking: pendingLink != nil && pendingLink?.document != workspace.documents[i].id) }
    for (i, reader) in readers.enumerated() {
      reader.linkTools.update(linking: pendingLink != nil && pendingLink?.document != workspace.documents[i].id)
    }
    readers[0].setPageControls(from: activeReader)
    readers[0].window?.isDocumentEdited = readers.contains { $0.isDirty }
    readers[0].setTandemTitle(workspace.title, activeName: activeReader.info?.url.lastPathComponent ?? "PDF")
  }
  func frameReady(_ reader: ReaderWindow) {
    updateHeaders()
    guard !isSettingUp else { return }
    let document = workspace.documents[index(of: reader)].id
    let marks = workspace.marks.flatMap { mark -> [(UUID, PassageAnchor, Bool, Bool)] in
      return [mark.source, mark.target].compactMap { $0 }.filter { $0.document == document }.map { (mark.id, $0, mark.target != nil, !mark.pdfAnnotation) }
    }
    reader.showMarks(marks)
    reader.linkTools.links = marks.filter { $0.2 && $0.1.page == reader.currentPage }.map { $0.0 }
    scheduleSave()
    if framesAreReady, let ready = onFramesReady {
      onFramesReady = nil; ready()
    }
  }
  func selectionChanged() { updateHeaders() }
  private func capturePositions() {
    for i in 0..<2 where readers[i].info != nil { workspace.positions[i] = readers[i].capturePosition() }
  }
  func scheduleSave() {
    guard !isSettingUp, !closing, !changingLayout else { return }
    saveWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.saveNow() }
    saveWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
  }
  func saveNow(completion: ((Bool) -> Void)? = nil) {
    guard !isSettingUp else { completion?(true); return }
    saveWork?.cancel(); capturePositions(); workspace.modified = Date()
    let snapshot = workspace, store = store, file = workspaceFile
    TandemStore.io.async { [weak self] in
      do {
        try store.save(snapshot)
        if let file { try JSONEncoder().encode(snapshot).write(to: file, options: .atomic) }
        DispatchQueue.main.async { completion?(true) }
      } catch {
        DispatchQueue.main.async { self?.activeReader.showError("Couldn’t save Tandem: \(error.localizedDescription)"); completion?(false) }
      }
    }
  }
  func search(query: String, matchCase: Bool, scope: Int, panel: ReaderWindow) {
    searchGeneration += 1
    let generation = searchGeneration
    for reader in readers { reader.stopScopedSearch() }
    searchUpdates = [:]; searchRows = []; searchNavigated = false
    searchPanel = panel; searchRequest = panel; searchQuery = query; searchCase = matchCase; searchScope = scope
    searchVisible = true
    let source = index(of: panel)
    searchTargets = scope == 0 ? [source] : scope == 1 ? [1 - source] : [source, 1 - source]
    panel.displayCombined([], complete: query.isEmpty, limited: false)
    guard !query.isEmpty else { return }
    for i in searchTargets {
      readers[i].setScopedQuery(query, matchCase: matchCase) { [weak self] update in
        guard let self, generation == searchGeneration else { return }
        searchUpdates[i] = update
        searchRows = searchTargets.flatMap { index in
          let name = self.workspace.documents[index].name
          return (self.searchUpdates[index]?.hits ?? []).map { TandemSearchRow(document: index, name: name, hit: $0) }
        }
        searchPanel?.displayCombined(searchRows, complete: searchFinished, limited: searchUpdates.values.contains { $0.limited })
        if !searchNavigated, let first = searchRows.first { searchNavigated = true; showSearchResult(first) }
        if searchFinished { searchRequest?.finishSearchCompletion() }
      }
    }
  }
  private func scopeForPanel(_ panel: ReaderWindow) -> Int {
    searchTargets.count == 2 ? 2 : searchTargets.isEmpty || searchTargets.first == index(of: panel) ? 0 : 1
  }
  func presentSearch(in reader: ReaderWindow) {
    searchPanel = reader
    reader.adoptSearch(query: searchQuery, matchCase: searchCase, scope: scopeForPanel(reader))
    reader.displayCombined(searchRows, complete: searchFinished, limited: searchUpdates.values.contains { $0.limited })
  }
  func cancelSearchWork() {
    searchGeneration += 1
    for reader in readers { reader.stopScopedSearch() }
    searchRows = []; searchUpdates = [:]
  }
  private var searchFinished: Bool { searchTargets.allSatisfy { searchUpdates[$0]?.complete == true } }
  func showSearchResult(_ row: TandemSearchRow) {
    activate(readers[row.document])
    let hit = row.hit
    readers[row.document].showAnchor(PassageAnchor(document: workspace.documents[row.document].id,
      page: hit.page, start: hit.start, length: hit.length, quote: "", rects: hit.rects))
  }
  func beginLink(pageOnly: Bool = false) {
    guard !isSettingUp, !exporting else { return }
    collapse(nil)
    for reader in readers { reader.hideSearch(); reader.canvas.dismissActions() }
    let i = activeIndex
    guard pageOnly || activeReader.selectedPassage != nil else { activeReader.showError("Select a passage first, or use Link This Page."); return }
    pendingLink = activeReader.anchor(document: workspace.documents[i].id)
    if pageOnly { pendingLink?.quote = ""; pendingLink?.rects = []; pendingLink?.length = 0 }
    if let source = pendingLink {
      activeReader.engine.enrich(source) { [weak self] enriched in
        if self?.pendingLink == source { self?.pendingLink = enriched }
      }
    }
    let other = readers[1 - i]
    other.clearTextSelection()
    activate(other)
    other.presentationWindow?.makeKeyAndOrderFront(nil)
    other.presentationWindow?.makeFirstResponder(other.canvas)
    updateHeaders()
  }
  func finishLink(completion: ((TandemMark) -> Void)? = nil) {
    guard let source = pendingLink, source.document != workspace.documents[activeIndex].id else {
      activeReader.showError("Select the other PDF to finish this link."); return
    }
    guard workspace.marks.count < 10000 else { activeReader.showError("This workspace has reached its annotation limit."); return }
    let target = activeReader.anchor(document: workspace.documents[activeIndex].id)
    pendingLink = nil; updateHeaders()
    for reader in readers { reader.clearTextSelection(); reader.canvas.dismissActions() }
    activeReader.engine.enrich(target) { [weak self] target in
      guard let self, !closing else { return }
      let mark = TandemMark(source: source, target: target)
      guard canAdd(mark) else { pendingLink = source; updateHeaders(); return }
      workspace.marks.append(mark)
      saveNow(); refreshMarks()
      completion?(mark)
    }
  }
  func addNote() {
    guard !isSettingUp, !exporting else { return }
    guard workspace.marks.count < 10000 else { return }
    let reader = activeReader, i = activeIndex, anchor = reader.anchor(document: workspace.documents[activeIndex].id)
    reader.editNote(title: "Add Note", text: "") { [weak self, weak reader] text in
      guard let self, let reader else { return }
      recordNote(anchor: anchor, passage: reader.selectedPassage, text: text, reader: reader, index: i)
    }
  }
  func recordNote(anchor: PassageAnchor, passage: TextPassage?, text: String, reader: ReaderWindow, index: Int, completion: ((TandemMark) -> Void)? = nil) {
      guard workspace.marks.count < 10000 else { return }
      var mark = TandemMark(source: anchor, note: String(text.prefix(16000)))
      guard canAdd(mark) else { return }
      if let passage {
        reader.engine.highlight(passage, note: text, id: mark.id, recordUndo: false) { [weak self] ok in
          guard let self else { return }
          mark.pdfAnnotation = ok
          workspace.marks.append(mark); saveNow(); frameReady(readers[index]); inspector?.reload(); completion?(mark)
        }
      } else { workspace.marks.append(mark); saveNow(); refreshMarks(); completion?(mark) }
  }
  func destination(_ id: UUID, from reader: ReaderWindow) -> PassageAnchor? {
    guard let mark = workspace.marks.first(where: { $0.id == id }), let target = mark.target else { return nil }
    return target.document == workspace.documents[index(of: reader)].id ? mark.source : target
  }
  func showMark(_ id: UUID?) {
    guard let id, let mark = workspace.marks.first(where: { $0.id == id }), let window = activeReader.presentationWindow else { return }
    if let target = destination(id, from: activeReader) { navigate(to: target); return }
    let alert = NSAlert()
    alert.messageText = "Note"
    alert.informativeText = [mark.source, mark.target].compactMap { $0 }.map { anchor in
      let name = workspace.documents.first { $0.id == anchor.document }?.name ?? "PDF"
      return "\(name) · Page \(anchor.page + 1)\n\(anchor.quote.prefix(250))"
    }.joined(separator: "\n\n") + (mark.note.isEmpty ? "" : "\n\n" + String(mark.note.prefix(1000)))
    alert.addButton(withTitle: mark.target == nil ? "Go to Passage" : "Follow Link")
    alert.addButton(withTitle: "Edit Note…"); alert.addButton(withTitle: "Remove"); alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let self else { return }
      if response == .alertFirstButtonReturn {
        let destination = mark.target.flatMap { $0.document == self.workspace.documents[self.activeIndex].id ? mark.source : $0 } ?? mark.source
        navigate(to: destination)
      } else if response == .alertSecondButtonReturn {
        activeReader.editNote(title: "Edit Note", text: mark.note) { [weak self] note in self?.editMark(id: id, note: note) }
      } else if response.rawValue == NSApplication.ModalResponse.alertThirdButtonReturn.rawValue { editMark(id: id, note: nil) }
    }
  }
  func editMark(id: UUID, note: String?) {
    guard !exporting else { return }
    guard let index = workspace.marks.firstIndex(where: { $0.id == id }) else { return }
    let mark = workspace.marks[index]
    if let note {
      var candidate = workspace; candidate.marks[index].note = note
      guard candidate.estimatedBytes <= 6_000_000 else { activeReader.showError("This workspace is full. Export or remove older notes before adding more text."); return }
    }
    let apply = { [weak self] in
      guard let self, let index = workspace.marks.firstIndex(where: { $0.id == id }) else { return }
      if let note { workspace.marks[index].note = note } else { workspace.marks.remove(at: index) }
      saveNow(); refreshMarks()
    }
    if mark.pdfAnnotation, let i = workspace.documents.firstIndex(where: { $0.id == mark.source.document }) {
      readers[i].engine.editAnnotation(id: id, page: mark.source.page, note: note) { [weak self] ok in
        if ok { apply() } else { self?.activeReader.showError("Couldn’t update the PDF annotation. The workspace was left unchanged.") }
      }
    } else { apply() }
  }
  private func refreshMarks() { for reader in readers { frameReady(reader) }; inspector?.reload() }
  private func canAdd(_ mark: TandemMark) -> Bool {
    var candidate = workspace; candidate.marks.append(mark)
    guard candidate.marks.count <= 10000, candidate.estimatedBytes <= 6_000_000 else {
      activeReader.showError("This workspace is full. Export or remove older notes before adding another connection."); return false
    }
    return true
  }
  func navigate(to anchor: PassageAnchor, completion: ((Bool) -> Void)? = nil) {
    guard let index = workspace.documents.firstIndex(where: { $0.id == anchor.document }) else { return }
    collapse(nil)
    backStack.append((activeIndex, activeReader.capturePosition()))
    if backStack.count > 100 { backStack.removeFirst() }
    activate(readers[index])
    readers[index].presentationWindow?.makeKeyAndOrderFront(nil)
    readers[index].presentationWindow?.makeFirstResponder(readers[index].canvas)
    readers[index].resolveAndShow(anchor, resolved: { [weak self] updated in
      guard let self else { return }
      for i in workspace.marks.indices {
        if workspace.marks[i].source == anchor { workspace.marks[i].source = updated }
        if workspace.marks[i].target == anchor { workspace.marks[i].target = updated }
      }
      scheduleSave()
    }, completion: completion)
  }
  func goBack() {
    guard let (index, position) = backStack.popLast() else { return }
    activate(readers[index]); readers[index].restorePosition(position)
  }
  func showConnections() { if inspector == nil { inspector = TandemInspector(session: self) }; inspector?.reload(); inspector?.showWindow(nil); inspector?.window?.makeKeyAndOrderFront(nil) }
  func handleEscape(in window: NSWindow) -> Bool {
    for reader in readers where reader.closeFocusedSearch(in: window) { return true }
    if pendingLink != nil { pendingLink = nil; updateHeaders(); return true }
    return false
  }
  private var closingPDF = false
  func closePDF(_ reader: ReaderWindow) {
    guard !closingPDF, !closing, !changingLayout else { return }
    guard !exporting else { reader.showError("Wait for the Tandem export to finish before closing."); return }
    closingPDF = true
    reader.confirmCanLeave(cancelled: { [weak self] in self?.closingPDF = false }) { [weak self] in
      self?.saveNow { [weak self] ok in
        guard let self else { return }
        closingPDF = false
        guard ok, reader.tandem === self, !exporting else { return }
        detach(closing: reader)
      }
    }
  }
  func closeWorkspace() {
    guard !closingPDF else { return }
    guard !exporting else { activeReader.showError("Wait for the Tandem export to finish before closing."); return }
    guard !closing else { return }
    readers[0].confirmCanLeave { [weak self] in
      self?.readers[1].confirmCanLeave { [weak self] in
        self?.saveNow { [weak self] ok in
          guard let self, ok else { return }
          closing = true; inspector?.close()
          for reader in readers { reader.closeWithoutPrompt() }
          onEnd?()
        }
      }
    }
  }
  func readerClosed(_ reader: ReaderWindow) { if !closing { closeWorkspace() } }
  func openIndependently() {
    guard !exporting, !closingPDF else { return }
    saveNow()
    detach(closing: nil)
  }
  private func detach(closing target: ReaderWindow?) {
    changingLayout = true; saveWork?.cancel()
    for reader in readers { reader.tandemReady = nil; reader.restoreContent(); reader.embeddedHost = nil; reader.configureTandem(nil) }
    root?.removeFromSuperview(); root = nil; panes = []
    let keep = target.map { readers[1 - index(of: $0)] }
      ?? readers.first(where: { $0.info != nil || $0.isOpening }) ?? readers[0]
    if target === readers[0], workspace.layout == .split,
       let host = target?.window, let survivor = keep.window {
      host.addTabbedWindow(survivor, ordered: .above)
    }
    for reader in readers where reader !== target {
      if reader !== keep && reader.info == nil && !reader.isOpening { reader.closeWithoutPrompt(); continue }
      reader.window?.minSize = CGSize(width: 840, height: 580)
      reader.window?.makeKeyAndOrderFront(nil)
      reader.setPresentationVisible(true)
      if reader.info != nil { reader.resumeAfterLayout() }
    }
    if let target {
      keep.window?.isDocumentEdited = keep.isDirty
      keep.setPageControls(from: keep)
      keep.window?.makeFirstResponder(keep.canvas)
      target.closeWithoutPrompt()
    }
    changingLayout = false; inspector?.close(); onEnd?()
  }
  func saveWorkspaceFile() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(exportedAs: "dev.3digit.ludicrouspdf.tandem", conformingTo: .json)]
    panel.nameFieldStringValue = workspace.title.replacingOccurrences(of: "/", with: "-") + ".tandem"
    panel.beginSheetModal(for: activeReader.presentationWindow!) { [weak self] response in
      guard let self, response == .OK, let url = panel.url else { return }
      workspaceFile = url; saveNow()
    }
  }
  func exportPackage() {
    guard !exporting else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [UTType(exportedAs: "dev.3digit.ludicrouspdf.tandempdf", conformingTo: .package)]
    panel.nameFieldStringValue = "\(workspace.title.replacingOccurrences(of: "/", with: "-")).tandempdf"
    panel.beginSheetModal(for: activeReader.presentationWindow!) { [weak self] response in
      guard let self, response == .OK, let url = panel.url else { return }
      exportPackage(to: url) { [weak self] error in
        guard let self else { return }
        if let error { activeReader.showError(error.localizedDescription) }
        else { NSWorkspace.shared.activateFileViewerSelecting([url]) }
      }
    }
  }
  func exportPackage(to destination: URL, completion: @escaping (Error?) -> Void) {
    guard !exporting else { completion(TandemError.message("A Tandem export is already running.")); return }
    exporting = true; capturePositions(); exportSnapshot = workspace
    for reader in readers { reader.setExportLocked(true) }
    let stage = destination.deletingLastPathComponent().appendingPathComponent(".tandem-export-\(UUID().uuidString)", isDirectory: true)
    TandemStore.io.async { [weak self] in
      do {
        try FileManager.default.createDirectory(at: stage.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        DispatchQueue.main.async { self?.exportDocument(0, stage: stage, destination: destination, completion: completion) }
      } catch { DispatchQueue.main.async { self?.finishExport(); completion(error) } }
    }
  }
  private func exportDocument(_ index: Int, stage: URL, destination: URL, completion: @escaping (Error?) -> Void) {
    if index == 2 {
      var manifest = exportSnapshot ?? workspace
      manifest.modified = Date()
      for i in 0..<2 {
        manifest.documents[i].path = "Documents/\(manifest.documents[i].id.uuidString).pdf"
        manifest.documents[i].bookmark = nil; manifest.documents[i].fileID = nil
      }
      TandemStore.io.async { [weak self] in
        do {
          for i in 0..<2 {
            manifest.documents[i].fingerprint = try TandemDocument.capture(stage.appendingPathComponent(manifest.documents[i].path)).fingerprint
          }
          try manifest.validate()
          try JSONEncoder().encode(manifest).write(to: stage.appendingPathComponent("manifest.tandem"), options: .atomic)
          try TandemStore.finishPackage(stage: stage, destination: destination)
          DispatchQueue.main.async { self?.finishExport(); completion(nil) }
        } catch { try? FileManager.default.removeItem(at: stage); DispatchQueue.main.async { self?.finishExport(); completion(error) } }
      }
      return
    }
    guard let source = readers[index].info?.url else { finishExport(); completion(TandemError.message("A PDF is not available.")); return }
    let file = stage.appendingPathComponent("Documents/\(workspace.documents[index].id.uuidString).pdf")
    readers[index].engine.needsExportSnapshot { [weak self] edited in
      guard let self else { return }
      let done: (Error?) -> Void = { [weak self] error in
        guard let self else { return }
        if let error {
          TandemStore.io.async { try? FileManager.default.removeItem(at: stage) }
          finishExport(); completion(error)
        } else { exportDocument(index + 1, stage: stage, destination: destination, completion: completion) }
      }
      if edited { readers[index].engine.save(to: file, markSaved: false, completion: done) }
      else {
        TandemStore.io.async {
          do { try FileManager.default.copyItem(at: source, to: file); DispatchQueue.main.async { done(nil) } }
          catch { DispatchQueue.main.async { done(error) } }
        }
      }
    }
  }
  private func finishExport() {
    exporting = false; exportSnapshot = nil
    for reader in readers { reader.setExportLocked(false) }
  }
  func searchDrawerChanged(open: Bool) { searchVisible = open }
}

final class TandemInspector: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
  private weak var session: TandemSession?
  private let table = NSTableView()
  init(session: TandemSession) {
    self.session = session
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 570, height: 460), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.title = "Tandem Links & Notes"; window.tabbingMode = .disallowed; window.center()
    super.init(window: window)
    table.addTableColumn(NSTableColumn(identifier: .init("mark"))); table.headerView = nil; table.rowHeight = 74
    table.dataSource = self; table.delegate = self; table.target = self; table.doubleAction = #selector(openMark)
    let scroll = NSScrollView(); scroll.documentView = table; scroll.hasVerticalScroller = true
    let open = NSButton(title: "Open Selected…", target: self, action: #selector(openMark)); open.bezelStyle = .rounded
    let stack = NSStackView(views: [scroll, open]); stack.orientation = .vertical; stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false; window.contentView!.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 16),
      stack.bottomAnchor.constraint(equalTo: window.contentView!.bottomAnchor, constant: -16),
      stack.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 16),
      stack.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -16),
      scroll.widthAnchor.constraint(equalTo: stack.widthAnchor),
    ])
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  func reload() { table.reloadData() }
  func numberOfRows(in tableView: NSTableView) -> Int { session?.workspace.marks.count ?? 0 }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard let session else { return nil }
    let mark = session.workspace.marks[row]
    let id = NSUserInterfaceItemIdentifier("connection")
    let cell = tableView.makeView(withIdentifier: id, owner: self) as? SearchResultCell ?? SearchResultCell(frame: .zero)
    cell.identifier = id
    let source = session.workspace.documents.first { $0.id == mark.source.document }?.name ?? "PDF"
    let target = mark.target.map { target in " ↔ \(session.workspace.documents.first { $0.id == target.document }?.name ?? "PDF") · Page \(target.page + 1)" } ?? ""
    cell.pageLabel.stringValue = "\(source) · Page \(mark.source.page + 1)\(target)"
    cell.pageLabel.lineBreakMode = .byTruncatingMiddle
    cell.contextLabel.stringValue = mark.note.isEmpty ? mark.source.quote : mark.note
    return cell
  }
  @objc private func openMark() {
    guard let session, session.workspace.marks.indices.contains(table.selectedRow) else { return }
    session.activeReader.presentationWindow?.makeKeyAndOrderFront(nil)
    session.showMark(session.workspace.marks[table.selectedRow].id)
  }
}
