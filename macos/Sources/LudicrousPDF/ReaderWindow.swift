import AppKit
import QuartzCore
import UniformTypeIdentifiers

private final class SidebarView: NSView {
  override func layout() {
    super.layout()
    guard let layer else { return }
    let rect = layer.bounds
    let radius = min(14, min(rect.width, rect.height) / 2)
    let path = CGMutablePath()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX - radius, y: rect.maxY),
      control: CGPoint(x: rect.maxX, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
    path.closeSubpath()
    let mask = layer.mask as? CAShapeLayer ?? CAShapeLayer()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    mask.frame = rect
    mask.path = path
    layer.mask = mask
    CATransaction.commit()
  }
}

final class OutlineNode: NSObject {
  let title: String
  let page: Int
  var children: [OutlineNode] = []
  init(_ title: String, page: Int) {
    self.title = title
    self.page = page
  }
}
struct SavedBookmark: Codable {
  let title: String
  let page: Int
}

final class ReaderWindow: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
  NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSSearchFieldDelegate,
  NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation
{
  let engine = PDFEngine()
  let canvas = PageCanvas(frame: .zero)
  let scroll = PDFScrollView()
  private var pageLayout = PDFPageLayout()
  private(set) var pageMode: PDFPageMode = .single
  private var cachedPixels: [Int: Int] = [:]
  private var previewWork: DispatchWorkItem?
  private var zoomWork: DispatchWorkItem?
  private var previewInFlight: Set<Int> = []
  private var changingPageGeometry = false
  private var zooming = false
  private var contentRevision: UInt64 = 0
  private var preserveZoomAnchor = false
  private var awaitingPageFrame = false
  var activeFrameReady: Bool { !awaitingPageFrame && canvas.image != nil && canvas.interactionEnabled }
  private(set) var displayedFrameCount = 0
  var zoomFactor: CGFloat { zoom }
  var pageImagesReady: Bool {
    !zooming && activeFrameReady && (pageMode == .single || (previewInFlight.isEmpty && wantedPages().allSatisfy { $0 == currentPage || canvas.pageImages[$0] != nil }))
  }
  var residentPageCount: Int { canvas.pageImages.count + (canvas.image == nil ? 0 : 1) }
  var residentPixelCount: Int { cachedPixels.values.reduce(0, +) + (canvas.image == nil ? 0 : lastFramePixelCount) }
  private let split = NSSplitView()
  private let sidebar = SidebarView()
  private let outline = NSOutlineView()
  private let outlineScroll = NSScrollView()
  private let sidebarTabs = NSSegmentedControl(
    labels: ["Contents", "Bookmarks"], trackingMode: .selectOne, target: nil, action: nil)
  private let sidebarMessage = NSTextField(wrappingLabelWithString: "")
  private let spinner = NSProgressIndicator()
  private let emptyState = NSView()
  private var pendingFocusClicks = 0
  let linkTools = TandemTools()
  private let readerSurface = ReaderSurface()
  private let titleLabel = NSTextField(labelWithString: AppIdentity.name)
  private let zoomPanel = NSVisualEffectView()
  private let fitPicker = NSPopUpButton()
  private let pageFlowPicker = NSPopUpButton()
  private let facingButton = NSButton()
  private var zoomControlsStack: NSStackView?
  let searchField = NSSearchField()
  private let caseButton = NSButton(checkboxWithTitle: "Match Case", target: nil, action: nil)
  private let searchPanel = NSVisualEffectView()
  private var searchDrawerPosition: NSLayoutConstraint!
  private var searchDrawerOpen = false
  private let searchResults = NSTableView()
  private let previousResult = NSButton()
  private let nextResult = NSButton()
  private let resultLabel = NSTextField(labelWithString: "")
  private var pageWidth: NSLayoutConstraint!
  private var pageHeight: NSLayoutConstraint!
  private var searchWork: DispatchWorkItem?
  private var searchHits: [SearchHit] = []
  private var selectedHit = -1
  private var searchComplete = true
  private var searchLimited = false
  private var searchCompletion: (() -> Void)?
  private var engineActive = true
  private var hasDisplayedPage = false
  private var rotationTurns = 0
  private var highlightGeneration = 0
  let pageField = NSTextField(string: "1")
  private let countLabel = NSTextField(labelWithString: "")
  private let zoomLabel = NSTextField(labelWithString: "100%")
  private var nodes: [OutlineNode] = []
  private var bookmarks: [SavedBookmark] = []
  private(set) var info: DocumentInfo?
  private(set) var currentPage = 0
  private var backPages: [Int] = []
  private var forwardPages: [Int] = []
  private var logicalPageSize = CGSize(width: 612, height: 792)
  private var zoom: CGFloat = 1
  private var fit: Fit = .width
  private var layoutGeneration = 0
  private var resizeWork: DispatchWorkItem?
  private var lastViewportSize = CGSize.zero
  private var suppressClose = false
  private(set) var isDirty = false
  var onFirstFrame: (() -> Void)?
  var onDocumentOpened: ((URL) -> Void)?
  var onOpenURLs: (([URL]) -> Void)?
  var onDroppedURLs: (([URL]) -> Void)?
  var onClosed: ((ReaderWindow) -> Void)?
  var onClosePDF: ((ReaderWindow) -> Void)?
  private var checkingClose = false
  var onWillClose: ((ReaderWindow) -> Void)?
  var launchPosition: TandemPosition?
  var contentsVisible: Bool { !sidebar.isHidden }
  var sessionPosition: TandemPosition { launchPosition ?? pendingPosition ?? capturePosition() }
  var onActivated: (() -> Void)?
  private(set) var openingURL: URL?
  var isOpening = false
  private(set) var isClosing = false
  weak var tandem: TandemSession?
  weak var embeddedHost: ReaderWindow?
  var presentationVisible = true
  var renderPixelBudget: CGFloat = 24_000_000
  var presentationWindow: NSWindow? { embeddedHost?.window ?? window }
  var tandemReady: (() -> Void)?
  private var pendingPosition: TandemPosition?
  private var scopePicker = NSSegmentedControl(labels: ["This PDF", "Other PDF", "Both"], trackingMode: .selectOne, target: nil, action: nil)
  private var combinedHits: [TandemSearchRow]?
  private var scopedUpdate: ((SearchUpdate) -> Void)?
  private let tandemOffer = NSButton(title: "", target: nil, action: nil)
  private var openSuggestedTandem: (() -> Void)?
  var selectedPassage: TextPassage? { canvas.passage }
  var onPassageChanged: ((TextPassage?) -> Void)?
  private(set) var lastFramePixelCount = 0
  private var exportLocked = false
  var searchMatchCount: Int { searchHits.count }
  enum Fit { case width, page, manual }

  private func clearPageCache() {
    engine.cancelPreviews(); previewWork?.cancel(); previewInFlight = []
    cachedPixels = [:]; canvas.pageImages = [:]; canvas.otherSearchRects = [:]
  }
  private func exchangeActiveImage(to page: Int) {
    guard currentPage != page else { return }
    engine.cancelPreviews(); previewInFlight = []
    if let image = canvas.image {
      canvas.pageImages[currentPage] = image; cachedPixels[currentPage] = lastFramePixelCount
    }
    canvas.image = canvas.pageImages.removeValue(forKey: page)
    lastFramePixelCount = cachedPixels.removeValue(forKey: page) ?? 0
  }
  private func wantedPages() -> [Int] {
    guard pageMode != .single, !pageLayout.frames.isEmpty else { return [currentPage] }
    let visible = pageLayout.visiblePages(in: scroll.contentView.bounds)
    var result = [currentPage]
    for page in visible where !result.contains(page) { result.append(page) }
    for page in pageLayout.visiblePages(in: scroll.contentView.bounds.insetBy(dx: -100, dy: -180)) where !result.contains(page) {
      result.append(page)
    }
    if !pageMode.isContinuous { result = result.filter { !pageLayout.frames[$0].isNull } }
    return Array(result.prefix(12))
  }
  private func displayPageFrames() {
    guard !pageLayout.frames.isEmpty else { canvas.pageFrames = [:]; return }
    let pages = wantedPages()
    canvas.pageFrames = Dictionary(uniqueKeysWithValues: pages.map { ($0, pageLayout.frames[$0]) })
    canvas.needsDisplay = true
  }
  private func desiredPreviewPixels(_ page: Int) -> Int {
    let size = pageLayout.size(page)
    let budget = renderPixelBudget / CGFloat(max(1, wantedPages().count))
    let scale = min(zoom * (presentationWindow?.backingScaleFactor ?? 2),
      sqrt(budget / (size.width * size.height)), 15_000 / max(size.width, size.height))
    return Int(max(1, floor(size.width * scale))) * Int(max(1, floor(size.height * scale)))
  }
  private func activateVisiblePage(_ page: Int) {
    guard pageMode != .single, page != currentPage, page >= 0, page < pageLayout.count else { return }
    engine.cancelLocation(); engine.clearSelection()
    canvas.cancelContextMenu(); canvas.annotations = []; canvas.selectedAnnotation = nil
    exchangeActiveImage(to: page)
    currentPage = page; canvas.activePage = page
    logicalPageSize = pageLayout.size(page); canvas.pageSize = logicalPageSize
    canvas.passage = nil; canvas.selectionRects = []; canvas.searchRects = []; canvas.activeSearchRects = []; canvas.marks = []
    pageField.stringValue = String(page + 1); sizePageField()
    render()
    // The render selecting this PDFium page is queued before the click input.
    canvas.interactionEnabled = !exportLocked
    tandem?.updateHeaders()
  }
  private func updatePageViewport(renderActive: Bool = true) {
    guard pageMode != .single, engineActive, isSelectedTab, info != nil, !zooming else { return }
    if renderActive {
      let visible = pageLayout.visiblePages(in: scroll.contentView.bounds)
      if !visible.contains(currentPage), let page = visible.first { activateVisiblePage(page) }
    }
    let wanted = wantedPages(), keep = Set(wanted)
    for page in Array(canvas.pageImages.keys) where !keep.contains(page) {
      canvas.pageImages.removeValue(forKey: page); cachedPixels.removeValue(forKey: page)
    }
    displayPageFrames()
    canvas.otherSearchRects = [:]
    for page in wanted where page != currentPage {
      let size = pageLayout.size(page)
      canvas.otherSearchRects[page] = searchHits.filter { $0.page == page }.flatMap(\.rects).map {
        PDFPageLayout.normalized($0, size: size, rotation: rotationTurns)
      }
    }
    let missing = wanted.filter { $0 != currentPage && cachedPixels[$0] != desiredPreviewPixels($0) && !previewInFlight.contains($0) }
    guard !missing.isEmpty else { return }
    // Replace the pending plan, retaining at most one in-flight PDFium raster.
    let pending = wanted.filter { $0 != currentPage && cachedPixels[$0] != desiredPreviewPixels($0) }
    previewInFlight = Set(pending)
    engine.previewPages(pending, scale: zoom * (presentationWindow?.backingScaleFactor ?? 2),
      pixelBudget: renderPixelBudget / CGFloat(max(1, wanted.count))) { [weak self] frame in
      guard let self, pageMode != .single, engineActive, isSelectedTab else { return }
      previewInFlight.remove(frame.index)
      guard wantedPages().contains(frame.index), frame.index != currentPage else { return }
      let old = pageLayout.size(frame.index)
      pageLayout.sizes[frame.index] = frame.size
      let pixels = frame.image.width * frame.image.height
      for page in Array(canvas.pageImages.keys) where page != frame.index && residentPixelCount - (cachedPixels[frame.index] ?? 0) + pixels > Int(renderPixelBudget) {
        canvas.pageImages.removeValue(forKey: page); cachedPixels.removeValue(forKey: page)
      }
      if residentPixelCount - (cachedPixels[frame.index] ?? 0) + pixels <= Int(renderPixelBudget) {
        canvas.pageImages[frame.index] = NSImage(cgImage: frame.image, size: frame.size)
        cachedPixels[frame.index] = pixels
      }
      if old != frame.size {
        let anchor = canvas.pageRect.minY - scroll.contentView.bounds.minY
        layoutPage()
        changingPageGeometry = true
        scroll.contentView.scroll(to: CGPoint(x: scroll.contentView.bounds.minX, y: canvas.pageRect.minY - anchor))
        scroll.reflectScrolledClipView(scroll.contentView); changingPageGeometry = false
      }
      canvas.needsDisplay = true
    }
  }
  func setPageMode(continuous: Bool, facing: Bool) {
    let mode: PDFPageMode = continuous ? (facing ? .continuousFacing : .continuous) : (facing ? .facing : .single)
    guard mode != pageMode else { return }
    clearPageCache(); pageMode = mode; pageLayout.mode = mode
    pageFlowPicker.selectItem(at: continuous ? 1 : 0); facingButton.state = facing ? .on : .off
    go(to: currentPage); tandem?.scheduleSave()
  }
  @objc func singlePageMode(_ sender: Any? = nil) { setPageMode(continuous: false, facing: pageMode.isFacing) }
  @objc func continuousPageMode(_ sender: Any? = nil) { setPageMode(continuous: true, facing: pageMode.isFacing) }
  @objc func toggleFacingPages(_ sender: Any? = nil) { setPageMode(continuous: pageMode.isContinuous, facing: !pageMode.isFacing) }
  @objc private func pageFlowChanged(_ sender: NSPopUpButton) {
    setPageMode(continuous: sender.indexOfSelectedItem == 1, facing: pageMode.isFacing)
  }
  func gestureZoom(_ factor: CGFloat, at point: CGPoint, ended: Bool) {
    guard info != nil, factor.isFinite, factor > 0, engineActive, !exportLocked else { return }
    canvas.cancelContextMenu()
    if let tandem, tandem.activeReader !== self { tandem.activate(self) }
    guard factor != 1 || zooming else { return }
    guard min(5, max(0.15, zoom * factor)) != zoom || zooming else { return }
    let oldPoint = canvas.convert(point, from: scroll)
    let anchorPage = canvas.pageFrames.first(where: { $0.value.contains(oldPoint) })?.key ?? currentPage
    let rect = canvas.pageFrames[anchorPage] ?? canvas.pageRect
    let unit = CGPoint(x: (oldPoint.x - rect.minX) / max(1, rect.width), y: (oldPoint.y - rect.minY) / max(1, rect.height))
    let offset = CGPoint(x: oldPoint.x - scroll.contentView.bounds.minX, y: oldPoint.y - scroll.contentView.bounds.minY)
    zooming = true; zoomWork?.cancel(); engine.cancelPreviews(); previewWork?.cancel(); previewInFlight = []
    preserveZoomAnchor = true; highlightGeneration += 1
    fit = .manual; fitPicker.selectItem(at: 3); zoom = min(5, max(0.15, zoom * factor))
    layoutPage()
    let updated = pageMode == .single ? canvas.pageRect : pageLayout.frames[anchorPage]
    changingPageGeometry = true
    scroll.contentView.scroll(to: CGPoint(x: updated.minX + unit.x * updated.width - offset.x,
      y: updated.minY + unit.y * updated.height - offset.y))
    scroll.reflectScrolledClipView(scroll.contentView); changingPageGeometry = false
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }; zooming = false; render()
    }
    zoomWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + (ended ? 0.01 : 0.09), execute: work)
    showZoomControls(true)
  }

  init() {
    let window = ReaderAppWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1220, height: 880),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = AppIdentity.name
    window.minSize = CGSize(width: 840, height: 580)
    window.center()
    window.titlebarAppearsTransparent = true
    window.toolbarStyle = .unified
    window.titleVisibility = .hidden
    window.tabbingIdentifier = "LudicrousPDF.PDF"
    window.tabbingMode = .preferred
    window.tab.attributedTitle = NSAttributedString(
      string: window.title, attributes: [.font: AppSettings.shared.font(offset: 1, weight: .medium)])
    let closeTab = NSButton(
      image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab") ?? NSImage(),
      target: window, action: #selector(NSWindow.performClose(_:)))
    closeTab.isBordered = false
    closeTab.contentTintColor = .labelColor
    closeTab.toolTip = "Close Tab"
    closeTab.setAccessibilityLabel("Close Tab")
    closeTab.widthAnchor.constraint(equalToConstant: 28).isActive = true
    closeTab.heightAnchor.constraint(equalToConstant: 26).isActive = true
    window.tab.accessoryView = closeTab
    window.acceptsMouseMovedEvents = true
    super.init(window: window)
    window.registerForDraggedTypes([.fileURL])
    window.onDropPDFs = { [weak self] urls in self?.onDroppedURLs?(urls) }
    window.onMouseDown = { [weak self, weak window] event in
      if let window { self?.tandem?.activate(at: event.locationInWindow, window: window) }
      guard let self, pageField.currentEditor() != nil else { return }
      let bounds = pageField.convert(pageField.bounds, to: nil)
      if !bounds.contains(event.locationInWindow) { pageEntered() }
    }
    window.onNavigationKey = { [weak self, weak window] event in
      guard let self, let window, window.attachedSheet == nil else { return false }
      let reader = tandem?.activeReader ?? self
      guard reader.info != nil, reader.pendingFocusClicks == 0, !reader.canvas.editingState.focusedText,
        window.firstResponder === window || window.firstResponder === reader.canvas ||
        window.firstResponder === reader.scroll else { return false }
      let modifiers = event.modifierFlags.intersection([.shift, .command, .control, .option])
      switch (event.specialKey, modifiers) {
      case (.leftArrow, .command): reader.historyBack(nil)
      case (.rightArrow, .command): reader.historyForward(nil)
      case (.leftArrow, []), (.upArrow, []): reader.previousPage()
      case (.rightArrow, []), (.downArrow, []): reader.nextPage()
      default:
        guard event.charactersIgnoringModifiers == " ", modifiers.isEmpty || modifiers == .shift else { return false }
        if modifiers == .shift { reader.previousPage() } else { reader.nextPage() }
      }
      return true
    }
    window.onEscape = { [weak self, weak window] in
      if let self, let window, tandem?.handleEscape(in: window) == true { return true }
      guard let self, let responder = window?.firstResponder, searchDrawerOpen else { return false }
      let editingSearch = searchField.currentEditor() === responder
      let insideDrawer = (responder as? NSView)?.isDescendant(of: searchPanel) == true
      guard editingSearch || insideDrawer else { return false }
      closeSearchDrawer()
      return true
    }
    window.delegate = self
    setupViews()
    setupToolbar()
    connectEngine()
    applyInterfaceSettings()
    sidebar.isHidden = !AppSettings.shared.showSidebar
    split.adjustSubviews()
    NotificationCenter.default.addObserver(
      self, selector: #selector(applyInterfaceSettings), name: AppSettings.changed, object: nil)
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  private func setupViews() {
    guard let content = window?.contentView else { return }
    split.isVertical = true
    split.dividerStyle = .thin
    split.autoresizingMask = [.width, .height]
    split.frame = content.bounds
    content.addSubview(split)
    split.translatesAutoresizingMaskIntoConstraints = false
    let guide = window!.contentLayoutGuide as! NSLayoutGuide
    NSLayoutConstraint.activate([
      split.topAnchor.constraint(equalTo: guide.topAnchor),
      split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      split.bottomAnchor.constraint(equalTo: content.bottomAnchor),
    ])
    sidebar.frame = NSRect(x: 0, y: 0, width: 255, height: split.bounds.height)
    sidebar.wantsLayer = true
    sidebar.layer?.masksToBounds = true
    let material = NSVisualEffectView(frame: sidebar.bounds)
    material.material = .sidebar
    material.blendingMode = .behindWindow
    material.autoresizingMask = [.width, .height]
    sidebar.addSubview(material)
    split.addArrangedSubview(sidebar)
    let reader = readerSurface
    split.addArrangedSubview(reader)
    split.setHoldingPriority(.defaultHigh, forSubviewAt: 0)
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.autohidesScrollers = true
    scroll.drawsBackground = false
    scroll.documentView = canvas
    scroll.onZoom = { [weak self] factor, point, ended in self?.gestureZoom(factor, at: point, ended: ended) }
    canvas.onPageActivate = { [weak self] page in self?.activateVisiblePage(page) }
    scroll.frame = reader.bounds
    scroll.autoresizingMask = [.width, .height]
    reader.addSubview(scroll)
    scroll.contentView.postsFrameChangedNotifications = true
    scroll.contentView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(self, selector: #selector(rememberTandemPosition),
      name: NSView.boundsDidChangeNotification, object: scroll.contentView)
    NotificationCenter.default.addObserver(
      self, selector: #selector(viewportChanged), name: NSView.frameDidChangeNotification,
      object: scroll.contentView)
    sidebarTabs.selectedSegment = 0
    sidebarTabs.target = self
    sidebarTabs.action = #selector(changeSidebar)
    sidebarTabs.translatesAutoresizingMaskIntoConstraints = false
    sidebar.addSubview(sidebarTabs)
    let column = NSTableColumn(identifier: .init("title"))
    column.title = "Contents"
    outline.addTableColumn(column)
    outline.outlineTableColumn = column
    outline.headerView = nil
    outline.indentationPerLevel = 15
    outline.style = .sourceList
    outline.rowSizeStyle = .custom
    outline.rowHeight = 30
    outline.dataSource = self
    outline.delegate = self
    outline.target = self
    outline.action = #selector(selectOutline)
    outline.autoresizesOutlineColumn = true
    let menu = NSMenu()
    menu.addItem(withTitle: "Rename…", action: #selector(renameBookmark), keyEquivalent: "")
      .target = self
    menu.addItem(withTitle: "Remove Bookmark", action: #selector(removeBookmark), keyEquivalent: "")
      .target = self
    outline.menu = menu
    outlineScroll.documentView = outline
    outlineScroll.hasVerticalScroller = true
    outlineScroll.autohidesScrollers = true
    outlineScroll.drawsBackground = false
    outlineScroll.translatesAutoresizingMaskIntoConstraints = false
    sidebar.addSubview(outlineScroll)
    sidebarMessage.font = .systemFont(ofSize: 13)
    sidebarMessage.textColor = .secondaryLabelColor
    sidebarMessage.alignment = .center
    sidebarMessage.translatesAutoresizingMaskIntoConstraints = false
    sidebar.addSubview(sidebarMessage)
    NSLayoutConstraint.activate([
      sidebarTabs.topAnchor.constraint(equalTo: sidebar.topAnchor, constant: 18),
      sidebarTabs.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 14),
      sidebarTabs.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -14),
      outlineScroll.topAnchor.constraint(equalTo: sidebarTabs.bottomAnchor, constant: 14),
      outlineScroll.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 8),
      outlineScroll.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -8),
      outlineScroll.bottomAnchor.constraint(equalTo: sidebar.bottomAnchor, constant: -8),
      sidebarMessage.topAnchor.constraint(equalTo: sidebarTabs.bottomAnchor, constant: 36),
      sidebarMessage.leadingAnchor.constraint(equalTo: sidebar.leadingAnchor, constant: 25),
      sidebarMessage.trailingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: -25),
    ])
    spinner.style = .spinning
    spinner.controlSize = .small
    spinner.isDisplayedWhenStopped = false
    spinner.translatesAutoresizingMaskIntoConstraints = false
    reader.addSubview(spinner)
    NSLayoutConstraint.activate([
      spinner.topAnchor.constraint(equalTo: reader.topAnchor, constant: 12),
      spinner.trailingAnchor.constraint(equalTo: reader.trailingAnchor, constant: -12),
      spinner.widthAnchor.constraint(equalToConstant: 16),
      spinner.heightAnchor.constraint(equalToConstant: 16),
    ])
    emptyState.frame = reader.bounds
    emptyState.autoresizingMask = [.width, .height]
    reader.addSubview(emptyState)
    let button = NSButton(title: "Open PDF…", target: self, action: #selector(openDocument))
    button.bezelStyle = .regularSquare
    button.keyEquivalent = "\r"
    button.controlSize = .large
    button.translatesAutoresizingMaskIntoConstraints = false
    emptyState.addSubview(button)
    NSLayoutConstraint.activate([
      button.widthAnchor.constraint(equalToConstant: 200),
      button.heightAnchor.constraint(equalToConstant: 60),
      button.centerXAnchor.constraint(equalTo: emptyState.centerXAnchor),
      button.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
    ])
    setupZoomPanel()
    setupSearchPanel()
    canvas.engine = engine
    canvas.input = { [weak self] kind, point, key, flags in
      guard let self else { return }
      // PDFium resolves the click asynchronously. Until then, leave Space and
      // arrows in the input queue behind the click instead of turning pages.
      let changesFocus = kind == 1 || kind == 6
      if changesFocus { pendingFocusClicks += 1 }
      engine.input(kind: kind, point: point, key: key, flags: flags, page: currentPage,
        completion: changesFocus ? { [weak self] in self?.pendingFocusClicks -= 1 } : nil)
    }
    canvas.insert = { [weak self] in self?.engine.insert($0) }
    split.setPosition(255, ofDividerAt: 0)
    scroll.isHidden = true
  }
  private func connectEngine() {
    engine.onFrame = { [weak self] frame in
      guard let self, !isClosing, !zooming, frame.index == currentPage, engineActive, isSelectedTab else { return }
      canvas.image = NSImage(cgImage: frame.image, size: frame.size)
      canvas.annotations = frame.annotations
      if let selected = canvas.selectedAnnotation {
        canvas.selectedAnnotation = frame.annotations.first { !$0.identifier.isEmpty ? $0.identifier == selected.identifier : $0.index == selected.index && $0.rects == selected.rects }
      }
      awaitingPageFrame = false
      displayedFrameCount += 1
      lastFramePixelCount = frame.image.width * frame.image.height
      for page in Array(canvas.pageImages.keys) where residentPixelCount > Int(renderPixelBudget) {
        canvas.pageImages.removeValue(forKey: page); cachedPixels.removeValue(forKey: page)
      }
      if frame.revision != contentRevision, pageMode != .single { clearPageCache() }
      contentRevision = frame.revision
      if pageMode != .single { updatePageViewport(renderActive: false) }
      canvas.interactionEnabled = !exportLocked
      canvas.needsDisplay = true
      spinner.stopAnimation(nil)
      hasDisplayedPage = true
      if let position = pendingPosition {
        pendingPosition = nil
        let rect = canvas.pageRect
        let point: CGPoint
        if pageMode != .single, let x = position.pageOffsetX, let y = position.pageOffsetY {
          point = CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        } else { point = CGPoint(x: position.scrollX * canvas.bounds.width, y: position.scrollY * canvas.bounds.height) }
        changingPageGeometry = true
        scroll.contentView.scroll(to: point)
        scroll.reflectScrolledClipView(scroll.contentView)
        changingPageGeometry = false
      }
      refreshHighlights(scrollToActive: !preserveZoomAnchor)
      preserveZoomAnchor = false
      tandem?.frameReady(self)
      if let callback = onFirstFrame {
        onFirstFrame = nil
        callback()
      }
    }
    engine.onSearch = { [weak self] update in self?.receiveSearch(update) }
    engine.onNavigate = { [weak self] in self?.go(to: $0) }
    engine.onDirty = { [weak self] in self?.setDirty($0) }
    engine.onURI = { [weak self] in self?.openExternal($0) }
    engine.onError = { [weak self] in self?.showError($0) }
    engine.onSelection = { [weak self] passage in
      guard let self, passage == nil || passage?.page == currentPage else { return }
      canvas.passage = passage
      if passage != nil { canvas.selectedAnnotation = nil }
      canvas.selectionRects = passage?.viewRects ?? []
      canvas.needsDisplay = true
      tandem?.selectionChanged()
      canvas.updateActions()
      onPassageChanged?(passage)
    }
    canvas.onActivate = { [weak self] in if let self { tandem?.activate(self) } }
    canvas.canClosePDF = { [weak self] in self?.canClosePDF == true }
    canvas.onAction = { [weak self] in self?.passageAction($0) }
    engine.onEditingState = { [weak self] state in
      self?.canvas.editingState = state
      if state.focusedText { self?.canvas.selectedAnnotation = nil }
    }
    engine.onAnnotationChange = { [weak self] page in
      guard let self else { return }
      if page == currentPage { canvas.selectedAnnotation = nil; canvas.passage = nil; canvas.selectionRects = []; engine.clearSelection() }
      canvas.pageImages.removeValue(forKey: page); cachedPixels.removeValue(forKey: page)
      if previewInFlight.contains(page) { engine.cancelPreviews(); previewInFlight = [] }
      updatePageViewport(renderActive: false)
    }
  }
  var onOpenPair: (() -> Void)?
  @objc private func openPair() { onOpenPair?() }
  private func setupToolbar() {
    let toolbar = NSToolbar(identifier: "LudicrousPDF.Reader")
    toolbar.delegate = self
    toolbar.displayMode = .iconOnly
    toolbar.allowsUserCustomization = false
    window?.toolbar = toolbar
  }
  func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    toolbarDefaultItemIdentifiers(toolbar)
  }
  func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
    [
      .init("sidebar"), .space, .init("identity"), .flexibleSpace,
      .init("pair"), .space, .init("page"), .space, .init("search"), .space,
      .init("bookmark"), .space, .init("save"),
    ]
  }
  private func iconButton(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
    let button = NSButton(
      image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(),
      target: self, action: action)
    button.bezelStyle = .texturedRounded
    button.contentTintColor = .labelColor
    button.toolTip = title
    button.setAccessibilityLabel(title)
    return button
  }
  func toolbar(
    _ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
    willBeInsertedIntoToolbar flag: Bool
  ) -> NSToolbarItem? {
    let item = NSToolbarItem(itemIdentifier: id)
    switch id.rawValue {
    case "pair":
      item.label = "Start Tandem Mode"
      item.toolTip = item.label
      item.view = iconButton("rectangle.split.2x1", item.label, #selector(openPair))
    case "sidebar":
      let button = iconButton("sidebar.left", "Sidebar", #selector(toggleSidebar))
      button.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        button.widthAnchor.constraint(equalToConstant: 40),
        button.heightAnchor.constraint(equalToConstant: 30),
      ])
      item.view = button
      item.label = "Sidebar"
      item.visibilityPriority = .high
    case "identity":
      titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
      titleLabel.lineBreakMode = .byTruncatingMiddle
      titleLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 190).isActive = true
      titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      item.view = titleLabel
      item.isBordered = false
      item.label = AppIdentity.name
      item.visibilityPriority = .high
    case "page":
      pageField.alignment = .center
      pageField.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
      pageHeight = pageField.heightAnchor.constraint(equalToConstant: 22)
      pageHeight.isActive = true
      pageField.isBezeled = false
      pageField.drawsBackground = false
      pageField.focusRingType = .default
      pageField.toolTip = "Go to page — click to edit"
      pageField.target = self
      pageField.action = #selector(pageEntered)
      pageField.delegate = self
      pageField.setAccessibilityLabel("Page number")
      pageWidth = pageField.widthAnchor.constraint(equalToConstant: 28)
      pageWidth.isActive = true
      countLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
      countLabel.textColor = .secondaryLabelColor
      countLabel.isHidden = info == nil
      let pageText = NSStackView(views: [pageField, countLabel])
      pageText.spacing = 3
      pageText.alignment = .centerY
      let previous = iconButton("chevron.left", "Previous Page", #selector(previousPage))
      let next = iconButton("chevron.right", "Next Page", #selector(nextPage))
      for button in [previous, next] {
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
      }
      let stack = NSStackView(views: [previous, pageText, next])
      stack.spacing = 6
      stack.alignment = .centerY
      item.view = stack
      item.label = "Page"
      item.visibilityPriority = .high
    case "search":
      item.view = iconButton("magnifyingglass", "Toggle Search", #selector(toggleSearchDrawer))
      item.label = "Search"
    case "bookmark":
      item.view = iconButton("bookmark", "Add Bookmark", #selector(addBookmark))
      item.label = "Bookmark"
    case "save":
      item.view = iconButton("square.and.arrow.down", "Save Copy…", #selector(saveDocument))
      item.label = "Save Copy"
    default: return nil
    }
    return item
  }
  private func setupSearchPanel() {
    readerSurface.wantsLayer = true
    readerSurface.layer?.masksToBounds = true
    searchPanel.material = .sidebar
    searchPanel.blendingMode = .withinWindow
    searchPanel.wantsLayer = true
    searchPanel.translatesAutoresizingMaskIntoConstraints = false
    searchPanel.isHidden = true
    readerSurface.addSubview(searchPanel)
    let heading = NSTextField(labelWithString: "Search")
    heading.font = .systemFont(ofSize: 14, weight: .semibold)
    let close = iconButton("xmark", "Close Search", #selector(closeSearchDrawer))
    close.widthAnchor.constraint(equalToConstant: 30).isActive = true
    close.heightAnchor.constraint(equalToConstant: 30).isActive = true
    let header = NSStackView(views: [heading, NSView(), close])
    searchField.placeholderString = "Search PDF"
    searchField.sendsSearchStringImmediately = true
    searchField.delegate = self
    searchField.target = self
    searchField.action = #selector(searchSubmitted)
    caseButton.target = self
    caseButton.action = #selector(caseChanged)
    caseButton.toolTip = "Match uppercase and lowercase letters exactly"
    resultLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    for (button, symbol, title, action) in [
      (previousResult, "chevron.up", "Previous Search Result", #selector(previousMatch)),
      (nextResult, "chevron.down", "Next Search Result", #selector(nextMatch)),
    ] {
      button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
      button.bezelStyle = .rounded
      button.target = self
      button.action = action
      button.toolTip = title
      button.setAccessibilityLabel(title)
      button.widthAnchor.constraint(equalToConstant: 36).isActive = true
      button.heightAnchor.constraint(equalToConstant: 30).isActive = true
      button.isEnabled = false
    }
    let navigation = NSStackView(views: [resultLabel, NSView(), previousResult, nextResult])
    navigation.spacing = 8
    scopePicker.selectedSegment = 0
    scopePicker.isHidden = true
    scopePicker.target = self
    scopePicker.action = #selector(scopeChanged)
    let controls = NSStackView(views: [header, searchField, scopePicker, caseButton, navigation])
    controls.orientation = .vertical
    controls.alignment = .leading
    controls.spacing = 12
    controls.translatesAutoresizingMaskIntoConstraints = false
    searchPanel.addSubview(controls)
    searchField.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true
    header.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true
    navigation.widthAnchor.constraint(equalTo: controls.widthAnchor).isActive = true
    let column = NSTableColumn(identifier: .init("result"))
    searchResults.addTableColumn(column)
    searchResults.headerView = nil
    searchResults.rowHeight = 72
    searchResults.style = .sourceList
    searchResults.dataSource = self
    searchResults.delegate = self
    searchResults.target = self
    searchResults.action = #selector(selectSearchResult)
    let resultsScroll = NSScrollView()
    resultsScroll.documentView = searchResults
    resultsScroll.hasVerticalScroller = true
    resultsScroll.autohidesScrollers = true
    resultsScroll.drawsBackground = false
    resultsScroll.translatesAutoresizingMaskIntoConstraints = false
    searchPanel.addSubview(resultsScroll)
    searchDrawerPosition = searchPanel.leadingAnchor.constraint(equalTo: readerSurface.trailingAnchor)
    NSLayoutConstraint.activate([
      searchDrawerPosition,
      searchPanel.widthAnchor.constraint(equalToConstant: 280),
      searchPanel.topAnchor.constraint(equalTo: readerSurface.topAnchor),
      searchPanel.bottomAnchor.constraint(equalTo: readerSurface.bottomAnchor),
      controls.topAnchor.constraint(equalTo: searchPanel.topAnchor, constant: 14),
      controls.leadingAnchor.constraint(equalTo: searchPanel.leadingAnchor, constant: 16),
      controls.trailingAnchor.constraint(equalTo: searchPanel.trailingAnchor, constant: -16),
      resultsScroll.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 12),
      resultsScroll.leadingAnchor.constraint(equalTo: searchPanel.leadingAnchor, constant: 12),
      resultsScroll.trailingAnchor.constraint(equalTo: searchPanel.trailingAnchor, constant: -12),
      resultsScroll.bottomAnchor.constraint(equalTo: searchPanel.bottomAnchor, constant: -12),
    ])
  }
  private func revealSearchPanel() {
    tandem?.searchDrawerChanged(open: true)
    setSearchDrawer(open: true)
  }
  @objc private func toggleSearchDrawer() {
    if searchDrawerOpen { closeSearchDrawer() } else { focusSearch() }
  }
  @objc private func closeSearchDrawer() {
    tandem?.searchDrawerChanged(open: false)
    presentationWindow?.makeFirstResponder(canvas)
    setSearchDrawer(open: false)
  }
  private func setSearchDrawer(open: Bool) {
    guard searchDrawerOpen != open else { return }
    searchDrawerOpen = open
    readerSurface.layoutSubtreeIfNeeded()
    searchPanel.isHidden = false
    NSAnimationContext.runAnimationGroup({ context in
      context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.16
      context.timingFunction = CAMediaTimingFunction(name: .easeOut)
      context.allowsImplicitAnimation = true
      searchDrawerPosition.constant = open ? -280 : 0
      readerSurface.layoutSubtreeIfNeeded()
    }, completionHandler: { [weak self] in
      guard let self else { return }
      searchPanel.isHidden = !searchDrawerOpen
    })
  }
  func numberOfRows(in tableView: NSTableView) -> Int { combinedHits?.count ?? searchHits.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let id = NSUserInterfaceItemIdentifier("search-result")
    let cell = tableView.makeView(withIdentifier: id, owner: self) as? SearchResultCell
      ?? SearchResultCell(frame: .zero)
    cell.identifier = id
    let hit = combinedHits?[row].hit ?? searchHits[row]
    cell.pageLabel.stringValue = combinedHits.map { "\($0[row].name) · Page \(hit.page + 1)" } ?? "Page \(hit.page + 1)"
    let both = combinedHits != nil && scopePicker.selectedSegment == 2
    cell.paneLabel.isHidden = !both
    if both, let result = combinedHits?[row] {
      let side = result.document == 0 ? "Left" : "Right"
      cell.pageLabel.stringValue = result.name
      cell.paneLabel.font = AppSettings.shared.font(offset: -1)
      cell.paneLabel.stringValue = "Page \(hit.page + 1) • \(side) Pane"
    }
    cell.pageLabel.lineBreakMode = .byTruncatingMiddle
    cell.pageLabel.font = AppSettings.shared.font(weight: .medium)
    let preview = NSMutableAttributedString(string: hit.context, attributes: [
      .font: AppSettings.shared.font(offset: -2), .foregroundColor: NSColor.secondaryLabelColor,
    ])
    if hit.contextMatch.length > 0, NSMaxRange(hit.contextMatch) <= preview.length {
      preview.addAttributes([
        .foregroundColor: NSColor.labelColor,
        .backgroundColor: AppColors.highlight,
        .font: AppSettings.shared.font(offset: -2, weight: .semibold),
      ], range: hit.contextMatch)
    }
    cell.contextLabel.attributedStringValue = preview
    cell.contextLabel.maximumNumberOfLines = 2
    cell.contextLabel.lineBreakMode = .byTruncatingTail
    cell.toolTip = hit.context
    return cell
  }
  @objc private func selectSearchResult() {
    if let rows = combinedHits, rows.indices.contains(searchResults.selectedRow) {
      selectedHit = searchResults.selectedRow
      updateMatchLabel()
      tandem?.showSearchResult(rows[selectedHit])
      return
    }
    guard searchHits.indices.contains(searchResults.selectedRow) else { return }
    selectedHit = searchResults.selectedRow
    showSearchHit()
  }
  private func setupZoomPanel() {
    zoomPanel.material = .hudWindow
    zoomPanel.blendingMode = .withinWindow
    zoomPanel.state = .active
    zoomPanel.wantsLayer = true
    zoomPanel.layer?.backgroundColor =
      NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
    zoomPanel.layer?.borderWidth = 0.5
    zoomPanel.layer?.borderColor = NSColor.separatorColor.cgColor
    zoomPanel.layer?.cornerRadius = 14
    zoomPanel.layer?.masksToBounds = true
    zoomPanel.translatesAutoresizingMaskIntoConstraints = false
    zoomPanel.isHidden = true
    readerSurface.addSubview(zoomPanel)
    zoomLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
    zoomLabel.alignment = .center
    zoomLabel.widthAnchor.constraint(equalToConstant: 44).isActive = true
    fitPicker.addItems(withTitles: ["Fit Width", "Fit Page", "Actual Size", "Custom"])
    fitPicker.menu?.autoenablesItems = false
    fitPicker.item(at: 3)?.isEnabled = false
    fitPicker.target = self
    fitPicker.action = #selector(fitChanged)
    fitPicker.bezelStyle = .texturedRounded
    pageFlowPicker.addItems(withTitles: ["Single", "Continuous"])
    pageFlowPicker.target = self; pageFlowPicker.action = #selector(pageFlowChanged(_:))
    pageFlowPicker.bezelStyle = .texturedRounded; pageFlowPicker.setAccessibilityLabel("Page flow")
    facingButton.image = NSImage(systemSymbolName: "rectangle.split.2x1", accessibilityDescription: "Facing Pages")
    facingButton.setButtonType(.pushOnPushOff); facingButton.bezelStyle = .texturedRounded
    facingButton.target = self; facingButton.action = #selector(toggleFacingPages(_:))
    facingButton.toolTip = "Facing Pages"; facingButton.setAccessibilityLabel("Facing Pages")
    facingButton.widthAnchor.constraint(equalToConstant: 30).isActive = true
    facingButton.heightAnchor.constraint(equalToConstant: 24).isActive = true
    let zoomRow = NSStackView(views: [
      iconButton("minus.magnifyingglass", "Zoom Out", #selector(zoomOut)), zoomLabel,
      iconButton("plus.magnifyingglass", "Zoom In", #selector(zoomIn)), fitPicker,
    ])
    let layoutRow = NSStackView(views: [pageFlowPicker, facingButton])
    zoomRow.spacing = 6; layoutRow.spacing = 6
    let stack = NSStackView(views: [zoomRow, layoutRow])
    zoomControlsStack = stack
    stack.spacing = 6
    stack.translatesAutoresizingMaskIntoConstraints = false
    zoomPanel.addSubview(stack)
    NSLayoutConstraint.activate([
      zoomPanel.leadingAnchor.constraint(equalTo: readerSurface.leadingAnchor, constant: 20),
      zoomPanel.bottomAnchor.constraint(equalTo: readerSurface.bottomAnchor, constant: -20),
      stack.leadingAnchor.constraint(equalTo: zoomPanel.leadingAnchor, constant: 10),
      stack.trailingAnchor.constraint(equalTo: zoomPanel.trailingAnchor, constant: -10),
      stack.topAnchor.constraint(equalTo: zoomPanel.topAnchor, constant: 8),
      stack.bottomAnchor.constraint(equalTo: zoomPanel.bottomAnchor, constant: -8),
    ])
    readerSurface.onHover = { [weak self] hovered in self?.showZoomControls(hovered) }
    readerSurface.onAppearanceChanged = { [weak self] in
      guard let self else { return }
      readerSurface.effectiveAppearance.performAsCurrentDrawingAppearance {
        self.zoomPanel.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.96).cgColor
        self.zoomPanel.layer?.borderColor = NSColor.separatorColor.cgColor
      }
    }
  }
  func showZoomControls(_ visible: Bool) {
    guard info != nil else { return }
    if !zoomPanel.isHidden && zoomPanel.alphaValue == (visible ? 1 : 0) { return }
    zoomPanel.isHidden = false
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.15
      zoomPanel.animator().alphaValue = visible ? 1 : 0
    }
  }
  private func layoutZoomControls() {
    guard let stack = zoomControlsStack else { return }
    let width = stack.arrangedSubviews.reduce(CGFloat(20) + stack.spacing) { $0 + $1.fittingSize.width }
    let orientation: NSUserInterfaceLayoutOrientation = width > readerSurface.bounds.width - 40 ? .vertical : .horizontal
    if stack.orientation != orientation {
      stack.orientation = orientation
      stack.alignment = orientation == .vertical ? .leading : .centerY
    }
  }
  private func sizePageField() {
    let font = pageField.font ?? .systemFont(ofSize: 12)
    pageWidth?.constant = max(
      28, ceil((pageField.stringValue as NSString).size(withAttributes: [.font: font]).width) + 16)
  }
  @objc private func applyInterfaceSettings() {
    let settings = AppSettings.shared
    titleLabel.font = settings.font(weight: .semibold)
    pageField.font = settings.font(offset: 2)
    if let font = pageField.font {
      pageHeight?.constant = ceil(font.ascender - font.descender + 4)
    }
    sizePageField()
    countLabel.font = settings.font(offset: -2)
    sidebarTabs.font = settings.font()
    sidebarMessage.font = settings.font()
    searchField.font = settings.font()
    caseButton.font = settings.font()
    resultLabel.font = settings.font(offset: -1)
    zoomLabel.font = settings.font(offset: -1, weight: .medium)
    fitPicker.font = settings.font(offset: -1)
    pageFlowPicker.font = settings.font(offset: -1)
    layoutZoomControls()
    outline.rowHeight = ceil(settings.font().ascender - settings.font().descender + 14)
    updateSearchHeight()
    window?.tab.attributedTitle = NSAttributedString(
      string: window?.title ?? AppIdentity.name, attributes: [.font: settings.font(offset: 1, weight: .medium)])
    outline.reloadData()
    searchResults.reloadData()
  }
  @objc func openDocument(_ sender: Any? = nil) {
    if let tandem, tandem.isSettingUp { tandem.choosePDF(in: self); return }
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf,
      UTType(exportedAs: "dev.3digit.ludicrouspdf.tandem", conformingTo: .json),
      UTType(exportedAs: "dev.3digit.ludicrouspdf.tandempdf", conformingTo: .package)]
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.beginSheetModal(for: presentationWindow!) { [weak self] answer in
      if answer == .OK { self?.onOpenURLs?(panel.urls) }
    }
  }
  func open(_ url: URL) { confirmCanLeave { [weak self] in self?.load(url) } }
  private func load(_ url: URL, password: String? = nil) {
    openingURL = url
    isOpening = true
    spinner.startAnimation(nil)
    canvas.interactionEnabled = false
    engine.open(url, password: password) { [weak self] result in
      guard let self else { return }
      isOpening = false
      openingURL = nil
      switch result {
      case .success(let document):
        info = document
        tandemOffer.isHidden = true
        openSuggestedTandem = nil
        pageLayout = PDFPageLayout(); pageLayout.count = document.pages
        pageLayout.mode = pageMode
        clearPageCache()
        searchField.isEnabled = true
        caseButton.isEnabled = true
        currentPage = 0
        backPages.removeAll()
        forwardPages.removeAll()
        titleLabel.stringValue = url.lastPathComponent
        titleLabel.toolTip = url.path
        window?.title = url.lastPathComponent
        window?.tab.attributedTitle = NSAttributedString(
          string: url.lastPathComponent,
          attributes: [.font: AppSettings.shared.font(offset: 1, weight: .medium)])
        window?.representedURL = url
        setDirty(false)
        let all = document.outline.map { OutlineNode($0.title, page: $0.page) }
        nodes = []
        for (index, entry) in document.outline.enumerated() {
          if entry.parent >= 0 && entry.parent < index {
            all[entry.parent].children.append(all[index])
          } else {
            nodes.append(all[index])
          }
        }
        let data = UserDefaults.standard.data(forKey: bookmarkKey) ?? Data()
        bookmarks = (try? JSONDecoder().decode([SavedBookmark].self, from: data)) ?? []
        countLabel.stringValue = "of \(document.pages)"
        countLabel.isHidden = false
        emptyState.isHidden = true
        scroll.isHidden = false
        reloadSidebar()
        switch AppSettings.shared.defaultFit {
        case .width: fit = .width; fitPicker.selectItem(at: 0)
        case .page: fit = .page; fitPicker.selectItem(at: 1)
        case .actual: fit = .manual; zoom = 1; fitPicker.selectItem(at: 2)
        }
        if let position = launchPosition {
          restorePosition(position, launching: true)
        }
        if isSelectedTab {
          go(to: currentPage, recordHistory: false)
          if let window, !(window.firstResponder is NSText), canvas.window === window { window.makeFirstResponder(canvas) }
        } else {
          engine.setActive(false)
          engineActive = false
          pageField.stringValue = String(currentPage + 1)
          sizePageField()
        }
        showZoomControls(true)
        onDocumentOpened?(url)
        launchPosition = nil
        tandemReady?()
      case .failure(let error):
        spinner.stopAnimation(nil)
        canvas.interactionEnabled = info != nil
        if (error as NSError).code == 4 {
          askPassword(url)
        } else {
          launchPosition = nil
          if tandem == nil { tandemReady = nil }
          showError(error.localizedDescription)
        }
      }
    }
  }
  private func askPassword(_ url: URL) {
    let alert = NSAlert()
    alert.messageText = "Unlock PDF"
    alert.informativeText = "Enter the password for \(url.lastPathComponent)."
    alert.addButton(withTitle: "Open")
    alert.addButton(withTitle: "Cancel")
    let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    alert.accessoryView = field
    alert.beginSheetModal(for: presentationWindow!) { [weak self] answer in
      if answer == .alertFirstButtonReturn { self?.load(url, password: field.stringValue) }
      else {
        self?.launchPosition = nil
        if self?.tandem == nil { self?.tandemReady = nil }
      }
    }
    alert.window.initialFirstResponder = field
  }
  @objc func historyBack(_ sender: Any?) {
    guard let page = backPages.popLast() else { return }
    forwardPages.append(currentPage)
    go(to: page, recordHistory: false)
  }
  @objc func historyForward(_ sender: Any?) {
    guard let page = forwardPages.popLast() else { return }
    backPages.append(currentPage)
    go(to: page, recordHistory: false)
  }
  func go(to page: Int, recordHistory: Bool = true) {
    guard let info, page >= 0, page < info.pages else { return }
    canvas.cancelContextMenu(); canvas.annotations = []; canvas.selectedAnnotation = nil
    engine.cancelLocation()
    if currentPage != page {
      if recordHistory {
        if backPages.count == 256 { backPages.removeFirst() }
        backPages.append(currentPage)
        forwardPages.removeAll()
      }
      canvas.passage = nil; canvas.selectionRects = []; engine.clearSelection()
    }
    if pageMode != .single { exchangeActiveImage(to: page) }
    currentPage = page
    canvas.activePage = page
    pageField.stringValue = String(page + 1)
    sizePageField()
    canvas.searchRects = []
    canvas.activeSearchRects = []
    canvas.interactionEnabled = false
    spinner.startAnimation(nil)
    layoutGeneration += 1
    let generation = layoutGeneration
    engine.pageSize(page) { [weak self] size in
      guard let self, generation == layoutGeneration else { return }
      logicalPageSize = size
      canvas.pageSize = size
      pageLayout.sizes[page] = size
      if page == 0 { pageLayout.estimate = size }
      if pageMode == .single { canvas.image = nil }
      layoutPage()
      let target = pageMode == .single ? CGRect.zero : pageLayout.frames[page]
      let origin = pageMode == .single ? CGPoint.zero : CGPoint(
        x: min(max(0, canvas.bounds.width - scroll.contentSize.width), max(0, target.minX - 24)),
        y: min(max(0, canvas.bounds.height - scroll.contentSize.height), max(0, target.minY - 24)))
      changingPageGeometry = true
      scroll.contentView.scroll(to: origin)
      scroll.reflectScrolledClipView(scroll.contentView)
      changingPageGeometry = false
      render()
    }
  }
  private func layoutPage() {
    layoutZoomControls()
    let viewport = scroll.contentSize
    // Reserve legacy scrollbar space even while it is auto-hidden. Fitting
    // against the changing clip-view size otherwise oscillates at thresholds.
    let gutter = scroll.scrollerStyle == .legacy
      ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    let fitViewport = CGSize(width: scroll.bounds.width - gutter, height: scroll.bounds.height - gutter)
    guard logicalPageSize.width > 0, logicalPageSize.height > 0 else { return }
    let spread = pageMode.isFacing ? pageLayout.spreadSize(currentPage) : logicalPageSize
    let gap: CGFloat = pageMode.isFacing && currentPage / 2 * 2 + 1 < pageLayout.count ? 16 : 0
    if fit == .width { zoom = max(0.1, (fitViewport.width - 48 - gap) / spread.width) }
    if fit == .page {
      zoom = max(
        0.1,
        min(
          (fitViewport.width - 48 - gap) / spread.width,
          (fitViewport.height - 48) / spread.height))
    }
    zoom = min(zoom, 5)
    canvas.zoom = zoom
    changingPageGeometry = true
    if pageMode == .single {
      canvas.pageFrames = [:]; canvas.resize(in: viewport)
    } else {
      pageLayout.mode = pageMode
      pageLayout.arrange(page: currentPage, zoom: zoom, viewport: viewport)
      canvas.setFrameSize(pageLayout.contentSize)
      displayPageFrames()
    }
    changingPageGeometry = false
    zoomLabel.stringValue = "\(Int(zoom*100))%"
  }
  private func render() {
    guard info != nil, engineActive, isSelectedTab else { return }
    let backing = presentationWindow?.backingScaleFactor ?? 2
    var scale = zoom * backing
    let area = logicalPageSize.width * logicalPageSize.height * scale * scale
    let budget = pageMode == .single ? renderPixelBudget : renderPixelBudget / CGFloat(max(1, wantedPages().count))
    if area > budget { scale *= sqrt(budget / area) }
    scale = min(scale, 15_000 / max(logicalPageSize.width, logicalPageSize.height))
    awaitingPageFrame = true
    canvas.interactionEnabled = !exportLocked && canvas.image != nil
    spinner.startAnimation(nil)
    engine.render(
      page: currentPage,
      pixels: CGSize(
        width: max(1, floor(logicalPageSize.width * scale)), height: max(1, floor(logicalPageSize.height * scale))))
  }
  @objc private func viewportChanged() {
    let size = scroll.bounds.size
    guard size != lastViewportSize else { return }
    lastViewportSize = size
    resizeWork?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self, info != nil, engineActive, isSelectedTab else { return }
      layoutPage()
      render()
    }
    resizeWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
  }
  private func setDirty(_ dirty: Bool) {
    isDirty = dirty
    window?.isDocumentEdited = dirty
    tandem?.updateHeaders()
  }
  @objc func previousPage(_ sender: Any? = nil) {
    let r = tandem?.activeReader ?? self
    let page = r.pageMode.adjacentPage(to: r.currentPage, forward: false)
    if page != r.currentPage { r.go(to: page) }
  }
  @objc func nextPage(_ sender: Any? = nil) {
    let r = tandem?.activeReader ?? self
    r.go(to: r.pageMode.adjacentPage(to: r.currentPage, forward: true))
  }
  @objc private func pageEntered() {
    if let tandem, tandem.activeReader !== self {
      if let page = Int(pageField.stringValue) { tandem.activeReader.go(to: page - 1) }
      tandem.updateHeaders(); presentationWindow?.makeFirstResponder(tandem.activeReader.canvas); return
    }
    if let page = Int(pageField.stringValue) { go(to: page - 1) }
    pageField.stringValue = String(currentPage + 1)
    sizePageField()
    presentationWindow?.makeFirstResponder(canvas)
  }
  @objc func focusPage(_ sender: Any? = nil) {
    presentationWindow?.makeFirstResponder(pageField)
    pageField.selectText(nil)
  }
  @objc func zoomIn(_ sender: Any? = nil) {
    gestureZoom(1.2, at: CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), ended: true)
  }
  @objc func zoomOut(_ sender: Any? = nil) {
    gestureZoom(1 / 1.2, at: CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), ended: true)
  }
  @objc func fitPage(_ sender: Any? = nil) {
    fit = .page
    fitPicker.selectItem(at: 1)
    layoutPage()
    render()
  }
  @objc func fitWidth(_ sender: Any? = nil) {
    fit = .width
    fitPicker.selectItem(at: 0)
    layoutPage()
    render()
  }
  @objc func actualSize(_ sender: Any? = nil) {
    fit = .manual
    zoom = 1
    fitPicker.selectItem(at: 2)
    layoutPage()
    render()
  }
  @objc func rotateLeft(_ sender: Any? = nil) { rotate(by: -1) }
  @objc func rotateRight(_ sender: Any? = nil) { rotate(by: 1) }
  @objc func resetRotation(_ sender: Any? = nil) { rotate(by: -rotationTurns) }
  private func rotate(by turns: Int) {
    guard info != nil else { return }
    rotationTurns = (rotationTurns + turns + 4) % 4
    clearPageCache()
    if abs(turns) % 2 == 1 {
      pageLayout.sizes = pageLayout.sizes.mapValues { CGSize(width: $0.height, height: $0.width) }
      pageLayout.estimate = CGSize(width: pageLayout.estimate.height, height: pageLayout.estimate.width)
    }
    engine.rotate(to: rotationTurns)
    go(to: currentPage)
  }
  @objc private func fitChanged(_ sender: NSPopUpButton) {
    fit =
      sender.indexOfSelectedItem == 0 ? .width : sender.indexOfSelectedItem == 1 ? .page : .manual
    if sender.indexOfSelectedItem == 2 { zoom = 1 }
    layoutPage()
    render()
  }
  @objc func toggleSidebar(_ sender: Any? = nil) {
    sidebar.isHidden.toggle()
    split.adjustSubviews()
    viewportChanged()
  }
  private var isSelectedTab: Bool {
    guard presentationVisible else { return false }
    guard let window = embeddedHost?.window ?? window, let group = window.tabGroup else { return true }
    return group.selectedWindow === window
  }
  func windowDidBecomeKey(_ notification: Notification) {
    onActivated?()
    if tandem?.workspace.layout == .windows { tandem?.activate(self) }
    tandem?.hostVisibilityChanged()
    guard isSelectedTab else { return }
    if !engineActive {
      engineActive = true
      engine.setActive(true)
      if info != nil {
        if hasDisplayedPage {
          layoutPage()
          render()
        } else {
          go(to: currentPage)
        }
        if !searchField.stringValue.isEmpty && !searchComplete { beginSearch() }
      }
    }
    tandem?.hostVisibilityChanged()
  }
  func windowDidResignKey(_ notification: Notification) {
    if let tandem { DispatchQueue.main.async { tandem.hostVisibilityChanged() }; return }
    DispatchQueue.main.async { [weak self] in
      guard let self, !isSelectedTab else { return }
      engineActive = false
      resizeWork?.cancel()
      searchWork?.cancel()
      engine.setActive(false)
      clearPageCache(); zoomWork?.cancel(); zooming = false
      canvas.image = nil
      canvas.interactionEnabled = false
      tandem?.hostVisibilityChanged()
    }
  }
  func windowWillClose(_ notification: Notification) {
    onWillClose?(self)
    isClosing = true
    tandem?.readerClosed(self)
    resizeWork?.cancel()
    searchWork?.cancel()
    clearPageCache(); zoomWork?.cancel(); canvas.image = nil
    engine.shutdown { [self] in onClosed?(self) }
  }
  func windowDidMiniaturize(_ notification: Notification) {
    if let tandem { tandem.hostVisibilityChanged() } else { setPresentationVisible(false) }
  }
  func windowDidDeminiaturize(_ notification: Notification) {
    if let tandem { tandem.hostVisibilityChanged() } else { setPresentationVisible(true) }
  }
  func controlTextDidChange(_ notification: Notification) {
    if notification.object as? NSTextField === pageField {
      sizePageField()
      return
    }
    guard notification.object as? NSSearchField === searchField else { return }
    if let tandem, !tandem.isSettingUp { tandem.cancelSearchWork(); combinedHits = [] }
    engine.cancelSearch()
    searchWork?.cancel()
    searchHits = []
    selectedHit = -1
    searchResults.reloadData()
    previousResult.isEnabled = false
    nextResult.isEnabled = false
    canvas.searchRects = []
    canvas.activeSearchRects = []
    canvas.needsDisplay = true
    resultLabel.stringValue = searchField.stringValue.isEmpty ? "" : "Searching…"
    let work = DispatchWorkItem { [weak self] in self?.beginSearch() }
    searchWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
  }
  @objc func focusSearch(_ sender: Any? = nil) {
    if let tandem, tandem.activeReader !== self {
      tandem.activeReader.focusSearch(sender); return
    }
    if let tandem, !tandem.isSettingUp { tandem.presentSearch(in: self) }
    revealSearchPanel()
    presentationWindow?.makeFirstResponder(searchField)
    searchField.selectText(nil)
  }
  @objc private func searchSubmitted() {
    if let event = NSApp.currentEvent, event.type == .keyDown, event.characters == "\r" {
      nextMatch()
    }
  }
  @objc private func caseChanged() { beginSearch() }
  func search(_ query: String, matchCase: Bool = false, scope: Int? = nil, completion: (() -> Void)? = nil) {
    revealSearchPanel()
    searchField.stringValue = query
    presentationWindow?.makeFirstResponder(searchField)
    caseButton.state = matchCase ? .on : .off
    if let scope { scopePicker.selectedSegment = scope }
    searchCompletion = completion
    beginSearch()
  }
  private func beginSearch() {
    if let tandem, !tandem.isSettingUp {
      tandem.search(query: searchField.stringValue, matchCase: caseButton.state == .on,
        scope: scopePicker.selectedSegment, panel: self)
      return
    }
    beginLocalSearch()
  }
  private func beginLocalSearch() {
    engine.cancelSearch()
    searchHits = []
    selectedHit = -1
    searchResults.reloadData()
    previousResult.isEnabled = false
    nextResult.isEnabled = false
    searchLimited = false
    canvas.searchRects = []
    canvas.activeSearchRects = []
    canvas.needsDisplay = true
    let query = searchField.stringValue
    searchComplete = query.isEmpty
    resultLabel.stringValue = query.isEmpty ? "" : "Searching…"
    guard !query.isEmpty, info != nil else {
      searchCompletion?()
      searchCompletion = nil
      return
    }
    engine.search(query, matchCase: caseButton.state == .on, from: currentPage)
  }
  private func receiveSearch(_ update: SearchUpdate) {
    searchHits = update.hits
    searchResults.reloadData()
    searchComplete = update.complete
    searchLimited = update.limited
    if let scopedUpdate {
      refreshHighlights(scrollToActive: false)
      scopedUpdate(update)
      return
    }
    resultLabel.toolTip = "\(update.scanned) of \(update.pages) pages searched"
    if selectedHit < 0 && !searchHits.isEmpty {
      selectedHit = 0
      showSearchHit()
    } else {
      refreshHighlights(scrollToActive: false)
    }
    updateMatchLabel()
    if update.complete, let completion = searchCompletion {
      searchCompletion = nil
      completion()
    }
  }
  private func updateMatchLabel() {
    let count = combinedHits?.count ?? searchHits.count
    previousResult.isEnabled = count > 0
    nextResult.isEnabled = count > 0
    if (0..<count).contains(selectedHit) {
      searchResults.selectRowIndexes(IndexSet(integer: selectedHit), byExtendingSelection: false)
      searchResults.scrollRowToVisible(selectedHit)
    }
    if count == 0 {
      resultLabel.stringValue =
        searchComplete ? (searchField.stringValue.isEmpty ? "" : "No results") : "Searching…"
    } else {
      resultLabel.stringValue =
        "\(selectedHit+1)/\(count)" + (searchLimited ? "+" : searchComplete ? "" : "…")
    }
  }
  @objc func nextMatch(_ sender: Any? = nil) {
    if let rows = combinedHits, !rows.isEmpty {
      selectedHit = (selectedHit + 1) % rows.count; updateMatchLabel(); tandem?.showSearchResult(rows[selectedHit]); return
    }
    guard !searchHits.isEmpty else { return }
    selectedHit = (selectedHit + 1) % searchHits.count
    showSearchHit()
  }
  @objc func previousMatch(_ sender: Any? = nil) {
    if let rows = combinedHits, !rows.isEmpty {
      selectedHit = (selectedHit - 1 + rows.count) % rows.count; updateMatchLabel(); tandem?.showSearchResult(rows[selectedHit]); return
    }
    guard !searchHits.isEmpty else { return }
    selectedHit = (selectedHit - 1 + searchHits.count) % searchHits.count
    showSearchHit()
  }
  private func showSearchHit() {
    guard searchHits.indices.contains(selectedHit) else { return }
    updateMatchLabel()
    let hit = searchHits[selectedHit]
    if currentPage != hit.page || canvas.image == nil {
      go(to: hit.page)
    } else {
      refreshHighlights(scrollToActive: true)
    }
  }
  private func refreshHighlights(scrollToActive: Bool) {
    highlightGeneration += 1
    let generation = highlightGeneration
    let page = currentPage
    let rects = searchHits.filter { $0.page == page }.flatMap(\.rects)
    let active =
      searchHits.indices.contains(selectedHit) && searchHits[selectedHit].page == page
      ? searchHits[selectedHit].rects : []
    engine.mapRects(rects, page: page) { [weak self] mapped in
      guard let self, generation == highlightGeneration, page == currentPage else { return }
      canvas.searchRects = mapped
      canvas.needsDisplay = true
    }
    engine.mapRects(active, page: page) { [weak self] mapped in
      guard let self, generation == highlightGeneration, page == currentPage else { return }
      canvas.activeSearchRects = mapped
      canvas.needsDisplay = true
      if scrollToActive, let first = mapped.first {
        canvas.scrollToVisible(canvas.rectForMatch(first).insetBy(dx: -30, dy: -40))
      }
    }
  }
  func validateCommand(_ action: String, item: NSMenuItem) -> Bool {
    if action == "historyBack:" { return !backPages.isEmpty }
    if action == "historyForward:" { return !forwardPages.isEmpty }
    if action == "singlePageMode:" { item.state = pageMode.isContinuous ? .off : .on }
    if action == "continuousPageMode:" { item.state = pageMode.isContinuous ? .on : .off }
    if action == "toggleFacingPages:" { item.state = pageMode.isFacing ? .on : .off }
    let highlightable = selectedPassage.map { !$0.rects.isEmpty && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
    if action == "highlightSelection:" { return highlightable && canvas.editingState.canAnnotate }
    if action == "annotateSelection:" { return (highlightable && canvas.editingState.canAnnotate) || (selectedPassage == nil && tandem?.isSettingUp == false) }
    if action == "editSelectedAnnotation:" || action == "deleteSelectedAnnotation:" { return canvas.selectedAnnotation?.editable == true }
    if action == "searchSelection:" { return selectedPassage?.text.isEmpty == false }
    if action == "searchInBrowser:" {
      return (selectedPassage?.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false && canvas.editingState.canCopyDocument) || canvas.editingState.copyable
    }
    if action == "copyPageText:" { return canvas.editingState.canCopyDocument && canvas.editingState.loaded }
    if action == "toggleSidebar:" {
      item.state = sidebar.isHidden ? .off : .on
      return true
    }
    if action == "fitWidth:" { item.state = fit == .width ? .on : .off }
    if action == "fitPage:" { item.state = fit == .page ? .on : .off }
    if action == "actualSize:" { item.state = fit == .manual && zoom == 1 ? .on : .off }
    if action == "nextMatch:" || action == "previousMatch:" { return !searchHits.isEmpty }
    return info != nil
  }
  private var bookmarkKey: String {
    "Brick.Bookmarks." + (info?.url.standardizedFileURL.path ?? "")
  }
  private func storeBookmarks() {
    if let data = try? JSONEncoder().encode(bookmarks) {
      UserDefaults.standard.set(data, forKey: bookmarkKey)
    }
    reloadSidebar()
  }
  @objc func addBookmark(_ sender: Any? = nil) {
    if let tandem, tandem.activeReader !== self { tandem.activeReader.addBookmark(sender); return }
    guard info != nil else { return }
    let alert = NSAlert()
    alert.messageText = "Add Bookmark"
    alert.addButton(withTitle: "Add")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = "Page \(currentPage+1)"
    alert.accessoryView = field
    alert.beginSheetModal(for: presentationWindow!) { [weak self] response in
      guard let self, response == .alertFirstButtonReturn else { return }
      bookmarks.append(
        SavedBookmark(
          title: field.stringValue.isEmpty ? "Page \(currentPage+1)" : field.stringValue,
          page: currentPage))
      sidebarTabs.selectedSegment = 1
      storeBookmarks()
    }
    alert.window.initialFirstResponder = field
  }
  @objc private func removeBookmark() {
    let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
    guard sidebarTabs.selectedSegment == 1, row >= 0, row < bookmarks.count else { return }
    bookmarks.remove(at: row)
    storeBookmarks()
  }
  @objc private func renameBookmark() {
    let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
    guard sidebarTabs.selectedSegment == 1, bookmarks.indices.contains(row), let window = presentationWindow else { return }
    let bookmark = bookmarks[row]
    let alert = NSAlert()
    alert.messageText = "Rename Bookmark"
    alert.addButton(withTitle: "Rename")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = bookmark.title
    field.setAccessibilityLabel("Bookmark name")
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.beginSheetModal(for: window) { [weak self] response in
      guard let self, response == .alertFirstButtonReturn, bookmarks.indices.contains(row) else { return }
      let title = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !title.isEmpty else { return }
      bookmarks[row] = SavedBookmark(title: title, page: bookmark.page)
      storeBookmarks()
      outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    field.selectText(nil)
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if item.action == #selector(renameBookmark) || item.action == #selector(removeBookmark) {
      let row = outline.clickedRow >= 0 ? outline.clickedRow : outline.selectedRow
      return sidebarTabs.selectedSegment == 1 && bookmarks.indices.contains(row)
    }
    return true
  }
  @objc private func changeSidebar() { reloadSidebar() }
  private var visibleNodes: [OutlineNode] {
    sidebarTabs.selectedSegment == 0
      ? nodes : bookmarks.map { OutlineNode($0.title, page: $0.page) }
  }
  // Bookmark nodes retain identity across datasource calls.
  private var bookmarkNodes: [OutlineNode] = []
  private var roots: [OutlineNode] { sidebarTabs.selectedSegment == 0 ? nodes : bookmarkNodes }
  private func reloadSidebar() {
    bookmarkNodes = bookmarks.map { OutlineNode($0.title, page: $0.page) }
    outline.reloadData()
    sidebarMessage.stringValue =
      sidebarTabs.selectedSegment == 0
      ? "No outline" : "No bookmarks"
    sidebarMessage.isHidden = info == nil || !roots.isEmpty
  }
  @objc private func selectOutline() {
    if let node = outline.item(atRow: outline.selectedRow) as? OutlineNode, node.page >= 0 {
      go(to: node.page)
    }
  }
  func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
    (item as? OutlineNode)?.children.count ?? roots.count
  }
  func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
    !((item as? OutlineNode)?.children.isEmpty ?? true)
  }
  func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
    (item as? OutlineNode)?.children[index] ?? roots[index]
  }
  func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any)
    -> NSView?
  {
    guard let node = item as? OutlineNode else { return nil }
    let identifier = NSUserInterfaceItemIdentifier("outline-cell")
    let cell =
      outline.makeView(withIdentifier: identifier, owner: self) as? NSTableCellView
      ?? NSTableCellView()
    if cell.textField == nil {
      let text = NSTextField(labelWithString: "")
      text.font = .systemFont(ofSize: 13)
      text.lineBreakMode = .byTruncatingTail
      text.translatesAutoresizingMaskIntoConstraints = false
      cell.addSubview(text)
      cell.textField = text
      cell.identifier = identifier
      NSLayoutConstraint.activate([
        text.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4),
        text.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
        text.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      ])
    }
    cell.textField?.stringValue = node.title
    cell.textField?.font = AppSettings.shared.font()
    cell.toolTip = node.title + (node.page >= 0 ? " — Page \(node.page+1)" : "")
    return cell
  }
  @objc func saveDocument(_ sender: Any? = nil) { (tandem?.activeReader ?? self).saveCopy() }
  private func saveCopy(completion: (() -> Void)? = nil, cancelled: (() -> Void)? = nil) {
    guard let info else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue =
      info.url.deletingPathExtension().lastPathComponent + " - edited.pdf"
    panel.title = "Save a Copy"
    panel.beginSheetModal(for: presentationWindow!) { [weak self] response in
      guard let self, response == .OK, let url = panel.url else {
        cancelled?()
        return
      }
      spinner.startAnimation(nil)
      engine.save(to: url) { [weak self] error in
        guard let self else { return }
        spinner.stopAnimation(nil)
        if let error {
          showError(error.localizedDescription)
          cancelled?()
        } else {
          completion?()
        }
      }
    }
  }
  func confirmCanLeave(cancelled: (() -> Void)? = nil, _ completion: @escaping () -> Void) {
    engine.checkDirty { [weak self] dirty in
      guard let self else { return }
      setDirty(isDirty || dirty)
      confirmAfterEdits(cancelled: cancelled, completion)
    }
  }
  private func confirmAfterEdits(cancelled: (() -> Void)?, _ completion: @escaping () -> Void) {
    guard isDirty else {
      completion()
      return
    }
    tandem?.activate(self)
    presentationWindow?.makeKeyAndOrderFront(nil)
    let alert = NSAlert()
    alert.messageText = "Save changes?"
    alert.informativeText = "\(info?.url.lastPathComponent ?? "This PDF") has unsaved changes."
    alert.addButton(withTitle: "Save Copy…")
    alert.addButton(withTitle: "Discard Changes")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: presentationWindow!) { [weak self] response in
      guard let self else { return }
      if response == .alertFirstButtonReturn {
        saveCopy(completion: completion, cancelled: cancelled)
      } else if response == .alertSecondButtonReturn {
        setDirty(false)
        completion()
      } else {
        cancelled?()
      }
    }
  }
  var canClosePDF: Bool {
    info != nil && !isOpening && !isClosing && !checkingClose && presentationWindow?.attachedSheet == nil
  }
  func closePDF() {
    guard canClosePDF else { return }
    if let tandem { tandem.closePDF(self); return }
    checkingClose = true
    confirmCanLeave(cancelled: { [weak self] in self?.checkingClose = false }) { [weak self] in
      guard let self else { return }
      checkingClose = false
      guard !isClosing, tandem == nil else { return }
      onClosePDF?(self)
    }
  }
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if suppressClose { return true }
    if checkingClose { return false }
    if let tandem { tandem.closeWorkspace(); return false }
    confirmCanLeave { [weak self] in
      self?.suppressClose = true
      self?.window?.performClose(nil)
    }
    return false
  }
  private func openExternal(_ text: String) {
    guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
      ["http", "https", "mailto"].contains(scheme)
    else { return }
    if !AppSettings.shared.confirmLinks { NSWorkspace.shared.open(url); return }
    let alert = NSAlert()
    alert.messageText = "Open this link?"
    alert.informativeText = url.absoluteString
    alert.addButton(withTitle: "Open Link")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: presentationWindow!) { response in
      if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
  }
  func showError(_ text: String) {
    spinner.stopAnimation(nil)
    let alert = NSAlert()
    alert.messageText = text
    alert.beginSheetModal(for: presentationWindow!)
  }
  func snapshot(to url: URL) throws {
    guard let view = window?.contentView?.superview,
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    if let data = rep.representation(using: .png, properties: [:]) { try data.write(to: url) }
  }
}

extension ReaderWindow {
  @objc private func scopeChanged() { beginSearch() }
  @objc private func rememberTandemPosition() {
    tandem?.scheduleSave()
    guard !changingPageGeometry, !zooming, pageMode != .single else { return }
    displayPageFrames()
    let wanted = Set(wantedPages())
    if !previewInFlight.isSubset(of: wanted) { engine.cancelPreviews(); previewInFlight = [] }
    for page in Array(canvas.pageImages.keys) where !wanted.contains(page) {
      canvas.pageImages.removeValue(forKey: page); cachedPixels.removeValue(forKey: page)
    }
    previewWork?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.updatePageViewport() }
    previewWork = work; DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: work)
  }
  func capturePosition() -> TandemPosition {
    TandemPosition(page: currentPage, zoom: Double(zoom),
      fit: fit == .width ? "width" : fit == .page ? "page" : "actual",
      scrollX: scroll.contentView.bounds.minX / max(1, canvas.bounds.width),
      scrollY: scroll.contentView.bounds.minY / max(1, canvas.bounds.height), rotation: rotationTurns,
      pageMode: pageMode.rawValue,
      pageOffsetX: (scroll.contentView.bounds.minX - canvas.pageRect.minX) / max(1, canvas.pageRect.width),
      pageOffsetY: (scroll.contentView.bounds.minY - canvas.pageRect.minY) / max(1, canvas.pageRect.height))
  }
  func restorePosition(_ position: TandemPosition, launching: Bool = false) {
    clearPageCache()
    pageMode = position.pageMode.flatMap(PDFPageMode.init(rawValue:)) ?? .single
    pageLayout.mode = pageMode
    pageFlowPicker.selectItem(at: pageMode.isContinuous ? 1 : 0); facingButton.state = pageMode.isFacing ? .on : .off
    rotationTurns = position.rotation
    engine.rotate(to: rotationTurns)
    zoom = position.zoom
    fit = position.fit == "width" ? .width : position.fit == "page" ? .page : .manual
    fitPicker.selectItem(at: fit == .width ? 0 : fit == .page ? 1 : zoom == 1 ? 2 : 3)
    pendingPosition = position
    let page = min(max(0, position.page), max(0, (info?.pages ?? 1) - 1))
    // Loading a restored background tab must not fetch or render its page.
    if launching { currentPage = page }
    else { go(to: page) }
  }
  func setPresentationVisible(_ visible: Bool) {
    presentationVisible = visible
    guard engineActive != visible else { return }
    engineActive = visible
    resizeWork?.cancel()
    engine.setActive(visible, cancelSearch: tandem == nil)
    if visible, info != nil {
      // Suspending releases PDFium's page, so reload it on the next visible frame.
      go(to: currentPage)
    } else if !visible {
      clearPageCache(); zoomWork?.cancel(); zooming = false
      canvas.image = nil
      canvas.interactionEnabled = false
    }
  }
  func updatePairControls() {
    let paired = tandem?.isSettingUp == false
    canvas.pairReader = paired ? self : nil
    canvas.hasPartner = paired
    scopePicker.isHidden = !paired
  }
  func configureTandem(_ session: TandemSession?) {
    tandem = session
    if let toolbar = window?.toolbar {
      if let index = toolbar.items.firstIndex(where: { $0.itemIdentifier.rawValue == "pair" }) {
        if session != nil { toolbar.removeItem(at: index) }
      } else if session == nil, let page = toolbar.items.firstIndex(where: { $0.itemIdentifier.rawValue == "page" }) {
        toolbar.insertItem(withItemIdentifier: .init("pair"), at: page)
      }
    }
    linkTools.removeFromSuperview()
    if session != nil {
      readerSurface.addSubview(linkTools, positioned: .below, relativeTo: searchPanel)
      linkTools.reader = self
      linkTools.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        linkTools.topAnchor.constraint(equalTo: readerSurface.topAnchor),
        linkTools.bottomAnchor.constraint(equalTo: readerSurface.bottomAnchor),
        linkTools.leadingAnchor.constraint(equalTo: readerSurface.leadingAnchor),
        linkTools.trailingAnchor.constraint(equalTo: readerSurface.trailingAnchor)
      ])
    }
    canvas.dismissActions()
    updatePairControls()
    renderPixelBudget = session == nil ? 24_000_000 : 12_000_000
    tandemOffer.isHidden = true
    if session == nil {
      engine.cancelSearch()
      combinedHits = nil; scopedUpdate = nil; canvas.marks = []
      countLabel.isHidden = info == nil
      if info == nil { titleLabel.stringValue = AppIdentity.name; window?.title = AppIdentity.name }
      if let name = info?.url.lastPathComponent {
        titleLabel.stringValue = name; window?.title = name
        window?.tab.attributedTitle = NSAttributedString(string: name, attributes: [.font: AppSettings.shared.font(offset: 1, weight: .medium)])
      }
    }
  }
  func takeContent() -> NSView {
    split.removeFromSuperview()
    split.translatesAutoresizingMaskIntoConstraints = true
    split.autoresizingMask = [.width, .height]
    return split
  }
  func restoreContent() {
    guard let window, let content = window.contentView else { return }
    split.removeFromSuperview()
    content.addSubview(split)
    split.translatesAutoresizingMaskIntoConstraints = false
    let guide = window.contentLayoutGuide as! NSLayoutGuide
    NSLayoutConstraint.activate([
      split.topAnchor.constraint(equalTo: guide.topAnchor),
      split.leadingAnchor.constraint(equalTo: content.leadingAnchor),
      split.trailingAnchor.constraint(equalTo: content.trailingAnchor),
      split.bottomAnchor.constraint(equalTo: content.bottomAnchor),
    ])
    content.layoutSubtreeIfNeeded()
  }
  func setContentsVisible(_ value: Bool) { sidebar.isHidden = !value; split.adjustSubviews() }
  func resumeAfterLayout() {
    resizeWork?.cancel()
    guard presentationVisible else { return }
    layoutPage(); render()
  }
  func showSuggestedTandem(_ matches: [TandemStore.Match], prompt: Bool,
    open: @escaping (TandemStore.Match, Bool) -> Void) {
    guard tandem == nil, let first = matches.first else { return }
    let name = first.partner.lastPathComponent
    guard let original = info?.url else { return }
    openSuggestedTandem = { [weak self] in
      guard let self, info?.url == original, tandem == nil, let window, window.attachedSheet == nil else { return }
      let picker = TandemPicker(matches: matches, original: original)
      let alert = NSAlert()
      alert.messageText = "Open in Tandem?"
      alert.informativeText = matches.count == 1
        ? "Choose a side for “\(original.lastPathComponent)”. “\(name)” will open on the other side."
        : "Choose a PDF to open with “\(original.lastPathComponent)”."
      alert.accessoryView = picker
      alert.addButton(withTitle: "Open Tandem")
      alert.addButton(withTitle: "This PDF Only")
      alert.beginSheetModal(for: window) { [weak self] response in
        guard let self, info?.url == original, tandem == nil else { return }
        tandemOffer.isHidden = true
        if response == .alertFirstButtonReturn { open(picker.choice, picker.side.selectedSegment == 0) }
      }
    }
    tandemOffer.title = matches.count == 1 ? "Open with \(name)" : "Choose Tandem PDF…"
    tandemOffer.target = self; tandemOffer.action = #selector(openSuggestion)
    tandemOffer.bezelStyle = .rounded
    tandemOffer.translatesAutoresizingMaskIntoConstraints = false
    tandemOffer.lineBreakMode = .byTruncatingMiddle
    if tandemOffer.superview == nil {
      readerSurface.addSubview(tandemOffer)
      NSLayoutConstraint.activate([
        tandemOffer.topAnchor.constraint(equalTo: readerSurface.topAnchor, constant: 12),
        tandemOffer.leadingAnchor.constraint(equalTo: readerSurface.leadingAnchor, constant: 20),
        tandemOffer.widthAnchor.constraint(lessThanOrEqualToConstant: 330),
      ])
    }
    tandemOffer.isHidden = false
    guard prompt, let window, window.isKeyWindow, window.attachedSheet == nil,
      !CommandLine.arguments.contains("--snapshot") else { return }
    openSuggestion()
  }
  @objc private func openSuggestion() { openSuggestedTandem?() }
  func anchor(document id: UUID) -> PassageAnchor {
    if let passage = selectedPassage {
      return PassageAnchor(document: id, page: passage.page, start: passage.start, length: passage.length,
        quote: String(passage.text.prefix(2000)), rects: passage.rects)
    }
    return PassageAnchor(document: id, page: currentPage, start: 0, length: 0, quote: "", rects: [])
  }
  func closeWithoutPrompt() { suppressClose = true; window?.performClose(nil) }
  func closeFocusedSearch(in window: NSWindow) -> Bool {
    guard searchDrawerOpen, let responder = window.firstResponder,
      searchField.currentEditor() === responder || (responder as? NSView)?.isDescendant(of: searchPanel) == true
    else { return false }
    closeSearchDrawer(); return true
  }
  func setScopedQuery(_ query: String, matchCase: Bool, update: @escaping (SearchUpdate) -> Void) {
    scopedUpdate = update
    searchField.stringValue = query; caseButton.state = matchCase ? .on : .off
    beginLocalSearch()
    if query.isEmpty { update(SearchUpdate(hits: [], scanned: 0, pages: info?.pages ?? 0, complete: true, limited: false)) }
  }
  func stopScopedSearch() { engine.cancelSearch(); scopedUpdate = nil }
  private func updateSearchHeight() {
    let both = tandem != nil && scopePicker.selectedSegment == 2
    let height = AppSettings.shared.fontSize * (both ? 4 : 3) + (both ? 40 : 33)
    if searchResults.rowHeight != height { searchResults.rowHeight = height }
  }
  func displayCombined(_ rows: [TandemSearchRow], complete: Bool, limited: Bool) {
    let previous = combinedHits.flatMap { $0.indices.contains(selectedHit) ? $0[selectedHit].key : nil }
    combinedHits = rows
    updateSearchHeight()
    searchComplete = complete; searchLimited = limited
    selectedHit = previous.flatMap { key in rows.firstIndex { $0.key == key } } ?? (rows.isEmpty ? -1 : 0)
    searchResults.reloadData(); updateMatchLabel()
    if complete, let completion = searchCompletion { searchCompletion = nil; completion() }
  }
  func adoptSearch(query: String, matchCase: Bool, scope: Int) {
    searchField.stringValue = query; caseButton.state = matchCase ? .on : .off; scopePicker.selectedSegment = scope
    revealSearchPanel()
  }
  func finishSearchCompletion() { let completion = searchCompletion; searchCompletion = nil; completion?() }
  func clearTextSelection() {
    canvas.passage = nil; canvas.selectionRects = []; canvas.needsDisplay = true; engine.clearSelection()
  }
  func hideSearch() { closeSearchDrawer() }
  func setExportLocked(_ value: Bool) {
    exportLocked = value; canvas.interactionEnabled = !value && canvas.image != nil
    engine.pauseTimers(value)
  }
  func resolveAndShow(_ anchor: PassageAnchor, resolved onResolved: ((PassageAnchor) -> Void)? = nil, completion: ((Bool) -> Void)? = nil) {
    spinner.startAnimation(nil)
    engine.locate(anchor) { [weak self] resolved in
      guard let self else { return }
      spinner.stopAnimation(nil)
      if let found = resolved { showAnchor(found) { completion?(true) }; onResolved?(found); return }
      completion?(false)
      go(to: min(anchor.page, max(0, (info?.pages ?? 1) - 1)))
      linkTools.showFallback()
    }
  }
  func openSearch(scope: Int, query: String) {
    scopePicker.selectedSegment = scope
    revealSearchPanel(); searchField.stringValue = query
    presentationWindow?.makeFirstResponder(searchField)
    beginSearch()
  }
  func setPageControls(from reader: ReaderWindow) {
    guard pageField.currentEditor() == nil else { return }
    pageField.stringValue = String(reader.currentPage + 1)
    countLabel.isHidden = reader.info == nil
    countLabel.stringValue = "of \(reader.info?.pages ?? 0)"
    sizePageField()
  }
  func setTandemTitle(_ title: String, activeName: String) {
    let label = tandem?.activeReader.info == nil ? "Tandem" : "Tandem · \(activeName)"
    if titleLabel.stringValue != label { titleLabel.stringValue = label }
    if window?.title != title {
      window?.title = title
      window?.tab.attributedTitle = NSAttributedString(string: title, attributes: [.font: AppSettings.shared.font(offset: 1, weight: .medium)])
    }
  }
  func showAnchor(_ anchor: PassageAnchor, completion: (() -> Void)? = nil) {
    go(to: anchor.page)
    let prior = onFirstFrame
    onFirstFrame = { [weak self] in
      prior?()
      guard let self else { return }
      engine.mapRects(anchor.rects, page: anchor.page) { [weak self] rects in
        guard let self else { return }
        canvas.activeSearchRects = rects; canvas.needsDisplay = true
        if let rect = rects.first { canvas.scrollToVisible(canvas.rectForMatch(rect).insetBy(dx: -25, dy: -40)) }
        completion?()
      }
    }
  }
  func showMarks(_ marks: [(UUID, PassageAnchor, Bool, Bool)]) {
    let page = currentPage
    let visible = marks.filter { $0.1.page == page }
    let counts = visible.map { $0.1.rects.count }
    engine.mapRects(visible.flatMap { $0.1.rects }, page: page) { [weak self] rects in
      guard let self, currentPage == page else { return }
      guard rects.count == counts.reduce(0, +) else { canvas.marks = []; return }
      var cursor = 0
      canvas.marks = zip(visible, counts).map { entry, count in
        defer { cursor += count }
        return (id: entry.0, rects: count == 0 ? [CGRect(x: 0.03, y: 0.03, width: 0, height: 0)] : Array(rects[cursor..<(cursor + count)]), linked: entry.2, fill: entry.3)
      }
      canvas.needsDisplay = true
    }
  }
  @objc func highlightSelection(_ sender: Any? = nil) { passageAction("highlight") }
  @objc func annotateSelection(_ sender: Any? = nil) { passageAction("note") }
  @objc func copyPageText(_ sender: Any? = nil) { engine.copyPageText() }
  @objc func searchSelection(_ sender: Any? = nil) { passageAction("searchThis") }
  @objc func searchInBrowser(_ sender: Any? = nil) {
    if let text = selectedPassage?.text, canvas.editingState.canCopyDocument {
      if let url = BrowserSearch.url(for: text) { NSWorkspace.shared.open(url) }
    } else if canvas.editingState.copyable {
      engine.selectedText { text in if let url = BrowserSearch.url(for: text) { NSWorkspace.shared.open(url) } }
    }
  }
  @objc func editSelectedAnnotation(_ sender: Any? = nil) { passageAction("editAnnotation") }
  @objc func deleteSelectedAnnotation(_ sender: Any? = nil) { passageAction("deleteAnnotation") }
  func passageAction(_ action: String) {
    if action == "closePDF" { closePDF(); return }
    if action == "searchBrowser" { searchInBrowser(); return }
    if action == "copyPage" { engine.copyPageText(); return }
    if ["editAnnotation", "deleteAnnotation", "copyAnnotationNote"].contains(action), let annotation = canvas.selectedAnnotation {
      if action == "deleteAnnotation" { canvas.clearTextSelection(nil) }
      if let tandem, let id = UUID(uuidString: annotation.identifier), let mark = tandem.workspace.marks.first(where: { $0.id == id }) {
        if action == "deleteAnnotation" { tandem.editMark(id: id, note: nil) }
        else if action == "copyAnnotationNote" {
          if !mark.note.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(mark.note, forType: .string) }
        } else { editNote(title: "Edit Note", text: mark.note) { note in tandem.editMark(id: id, note: note) } }
      } else if action == "deleteAnnotation" {
        engine.updateAnnotation(annotation, note: nil) { [weak self] ok in if !ok { self?.showError("Couldn’t remove the annotation.") } }
      } else {
        engine.annotationNote(annotation) { [weak self] note in
          guard let self else { return }
          guard let note else { showError("Couldn’t read this note. It may have changed or be too large to edit."); return }
          if action == "copyAnnotationNote" {
            if !note.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(note, forType: .string) }
          } else { editNote(title: "Edit Note", text: note) { [weak self] value in
            self?.engine.updateAnnotation(annotation, note: value) { [weak self] ok in if !ok { self?.showError("Couldn’t update the annotation.") } }
          } }
        }
      }
      return
    }
    if let tandem, !tandem.isSettingUp {
      tandem.activate(self)
      if action.hasPrefix("mark:") { tandem.showMark(UUID(uuidString: String(action.dropFirst(5)))); return }
      if action == "link" { tandem.beginLink(); return }
      if action == "searchOther" || action == "searchBoth" || action == "searchThis" {
        openSearch(scope: action == "searchOther" ? 1 : action == "searchBoth" ? 2 : 0,
          query: String((selectedPassage?.text ?? "").prefix(512))); return
      }
      if action == "note" { tandem.addNote(); return }
    }
    guard let passage = selectedPassage else { return }
    if action == "searchThis" { search(String(passage.text.prefix(512))); return }
    if action == "highlight" {
      addHighlight(passage, note: "")
    } else if action == "note" {
      editNote(title: "Add Note", text: "") { [weak self] note in
        self?.addHighlight(passage, note: note)
      }
    }
  }
  private func addHighlight(_ passage: TextPassage, note: String) {
    let id = UUID()
    engine.highlight(passage, note: note, id: id) { [weak self] ok in
      guard let self else { return }
      if !ok { showError("Couldn’t add the highlight."); return }
      canvas.passage = nil; canvas.selectionRects = []; engine.clearSelection()
      canvas.selectedAnnotation = canvas.annotations.first { $0.identifier == id.uuidString }
    }
  }
  func editNote(title: String, text: String, save: @escaping (String) -> Void) {
    guard let window = presentationWindow else { return }
    let alert = NSAlert(); alert.messageText = title
    alert.addButton(withTitle: "Save"); alert.addButton(withTitle: "Cancel")
    let editor = NSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 150))
    editor.isRichText = false; editor.font = AppSettings.shared.font(); editor.string = text
    let scroll = NSScrollView(frame: editor.frame)
    scroll.hasVerticalScroller = true; scroll.documentView = editor
    editor.autoresizingMask = [.width]; editor.isVerticallyResizable = true
    editor.textContainer?.widthTracksTextView = true
    alert.accessoryView = scroll; alert.window.initialFirstResponder = editor
    alert.beginSheetModal(for: window) { [weak self] response in
      guard response == .alertFirstButtonReturn else { return }
      guard editor.string.count <= 16000 else { self?.showError("Notes can contain up to 16,000 characters."); return }
      save(editor.string)
    }
  }
}

final class TandemPicker: NSStackView {
  private let matches: [TandemStore.Match]
  let companions = NSPopUpButton(frame: .zero, pullsDown: false)
  let side = NSSegmentedControl(labels: ["Left", "Right"], trackingMode: .selectOne, target: nil, action: nil)
  var choice: TandemStore.Match { matches[companions.indexOfSelectedItem] }

  init(matches: [TandemStore.Match], original: URL) {
    self.matches = matches
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 8
    let width: CGFloat = matches.count > 1 ? 320 : 260
    let names = Dictionary(grouping: matches, by: { $0.partner.lastPathComponent })
    for match in matches {
      let name = match.partner.lastPathComponent
      let title = names[name]?.count == 1 ? name : "\(name) — \(match.partner.deletingLastPathComponent().path)"
      let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
      item.toolTip = match.partner.path
      companions.menu?.addItem(item)
    }
    companions.selectItem(at: 0)
    companions.target = self
    companions.action = #selector(changed)
    if matches.count > 1 {
      companions.setAccessibilityLabel("Companion PDF")
      companions.lineBreakMode = .byTruncatingMiddle
      companions.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      addArrangedSubview(companions)
      companions.widthAnchor.constraint(equalToConstant: width).isActive = true
      let label = NSTextField(labelWithString: "Position of \(original.lastPathComponent)")
      label.lineBreakMode = .byTruncatingMiddle
      label.toolTip = original.lastPathComponent
      addArrangedSubview(label)
      label.widthAnchor.constraint(equalToConstant: width).isActive = true
    }
    side.setAccessibilityLabel("Position of \(original.lastPathComponent)")
    side.segmentDistribution = .fillEqually
    addArrangedSubview(side)
    side.widthAnchor.constraint(equalToConstant: width).isActive = true
    changed()
    frame.size = fittingSize
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  @objc private func changed() {
    side.selectedSegment = choice.currentOnLeft ? 0 : 1
  }
}
