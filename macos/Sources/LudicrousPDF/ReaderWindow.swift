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
  let scroll = NSScrollView()
  private let split = NSSplitView()
  private let sidebar = SidebarView()
  private let outline = NSOutlineView()
  private let outlineScroll = NSScrollView()
  private let sidebarTabs = NSSegmentedControl(
    labels: ["Contents", "Bookmarks"], trackingMode: .selectOne, target: nil, action: nil)
  private let sidebarMessage = NSTextField(wrappingLabelWithString: "")
  private let spinner = NSProgressIndicator()
  private let emptyState = NSView()
  private let readerSurface = ReaderSurface()
  private let titleLabel = NSTextField(labelWithString: "Ludicrous PDF")
  private let zoomPanel = NSVisualEffectView()
  private let fitPicker = NSPopUpButton()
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
  private var logicalPageSize = CGSize(width: 612, height: 792)
  private var zoom: CGFloat = 1
  private var fit: Fit = .width
  private var layoutGeneration = 0
  private var resizeWork: DispatchWorkItem?
  private var timer: Timer?
  private var suppressClose = false
  private(set) var isDirty = false
  var onFirstFrame: (() -> Void)?
  var onDocumentOpened: ((URL) -> Void)?
  var onOpenURLs: (([URL]) -> Void)?
  var onDroppedURLs: (([URL]) -> Void)?
  var onClosed: ((ReaderWindow) -> Void)?
  var onActivated: (() -> Void)?
  var isOpening = false
  var searchMatchCount: Int { searchHits.count }
  enum Fit { case width, page, manual }

  init() {
    let window = ReaderAppWindow(
      contentRect: NSRect(x: 0, y: 0, width: 1220, height: 880),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = "Ludicrous PDF"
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
    window.onMouseDown = { [weak self] event in
      guard let self, pageField.currentEditor() != nil else { return }
      let bounds = pageField.convert(pageField.bounds, to: nil)
      if !bounds.contains(event.locationInWindow) { pageEntered() }
    }
    window.onEscape = { [weak self, weak window] in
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
    timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
      guard let self, engineActive else { return }
      engine.tick()
    }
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
    scroll.frame = reader.bounds
    scroll.autoresizingMask = [.width, .height]
    reader.addSubview(scroll)
    scroll.contentView.postsFrameChangedNotifications = true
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
    button.bezelStyle = .rounded
    button.keyEquivalent = "\r"
    button.controlSize = .large
    button.translatesAutoresizingMaskIntoConstraints = false
    emptyState.addSubview(button)
    NSLayoutConstraint.activate([
      button.centerXAnchor.constraint(equalTo: emptyState.centerXAnchor),
      button.centerYAnchor.constraint(equalTo: emptyState.centerYAnchor),
    ])
    setupZoomPanel()
    setupSearchPanel()
    canvas.engine = engine
    canvas.input = { [weak self] kind, point, key, flags in
      self?.engine.input(kind: kind, point: point, key: key, flags: flags)
    }
    canvas.insert = { [weak self] in self?.engine.insert($0) }
    split.setPosition(255, ofDividerAt: 0)
    scroll.isHidden = true
  }
  private func connectEngine() {
    engine.onFrame = { [weak self] frame in
      guard let self, frame.index == currentPage, engineActive, isSelectedTab else { return }
      canvas.image = NSImage(cgImage: frame.image, size: frame.size)
      canvas.interactionEnabled = true
      canvas.needsDisplay = true
      spinner.stopAnimation(nil)
      hasDisplayedPage = true
      refreshHighlights(scrollToActive: true)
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
  }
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
      .init("page"), .space, .init("search"), .space,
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
      item.label = "Ludicrous PDF"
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
    let controls = NSStackView(views: [header, searchField, caseButton, navigation])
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
    setSearchDrawer(open: true)
  }
  @objc private func toggleSearchDrawer() {
    if searchDrawerOpen { closeSearchDrawer() } else { focusSearch() }
  }
  @objc private func closeSearchDrawer() {
    window?.makeFirstResponder(canvas)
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
  func numberOfRows(in tableView: NSTableView) -> Int { searchHits.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    let id = NSUserInterfaceItemIdentifier("search-result")
    let cell = tableView.makeView(withIdentifier: id, owner: self) as? SearchResultCell
      ?? SearchResultCell(frame: .zero)
    cell.identifier = id
    let hit = searchHits[row]
    cell.pageLabel.stringValue = "Page \(hit.page + 1)"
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
    cell.toolTip = hit.context
    return cell
  }
  @objc private func selectSearchResult() {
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
    let stack = NSStackView(views: [
      iconButton("minus.magnifyingglass", "Zoom Out", #selector(zoomOut)), zoomLabel,
      iconButton("plus.magnifyingglass", "Zoom In", #selector(zoomIn)), fitPicker,
    ])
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
    zoomPanel.isHidden = false
    NSAnimationContext.runAnimationGroup { context in
      context.duration = 0.15
      zoomPanel.animator().alphaValue = visible ? 1 : 0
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
    outline.rowHeight = ceil(settings.font().ascender - settings.font().descender + 14)
    searchResults.rowHeight = settings.fontSize * 3 + 33
    window?.tab.attributedTitle = NSAttributedString(
      string: window?.title ?? "Ludicrous PDF", attributes: [.font: settings.font(offset: 1, weight: .medium)])
    outline.reloadData()
    searchResults.reloadData()
  }
  @objc func openDocument(_ sender: Any? = nil) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.pdf]
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = true
    panel.beginSheetModal(for: window!) { [weak self] answer in
      if answer == .OK { self?.onOpenURLs?(panel.urls) }
    }
  }
  func open(_ url: URL) { confirmCanLeave { [weak self] in self?.load(url) } }
  private func load(_ url: URL, password: String? = nil) {
    isOpening = true
    spinner.startAnimation(nil)
    canvas.interactionEnabled = false
    engine.open(url, password: password) { [weak self] result in
      guard let self else { return }
      isOpening = false
      switch result {
      case .success(let document):
        info = document
        searchField.isEnabled = true
        caseButton.isEnabled = true
        currentPage = 0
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
        if isSelectedTab {
          go(to: 0)
        } else {
          engine.setActive(false)
          engineActive = false
          pageField.stringValue = "1"
          sizePageField()
        }
        showZoomControls(true)
        onDocumentOpened?(url)
      case .failure(let error):
        spinner.stopAnimation(nil)
        canvas.interactionEnabled = info != nil
        if (error as NSError).code == 4 {
          askPassword(url)
        } else {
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
    alert.beginSheetModal(for: window!) { [weak self] answer in
      if answer == .alertFirstButtonReturn { self?.load(url, password: field.stringValue) }
    }
    alert.window.initialFirstResponder = field
  }
  func go(to page: Int) {
    guard let info, page >= 0, page < info.pages else { return }
    currentPage = page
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
      canvas.image = nil
      layoutPage()
      scroll.contentView.scroll(to: .zero)
      scroll.reflectScrolledClipView(scroll.contentView)
      render()
    }
  }
  private func layoutPage() {
    let viewport = scroll.contentSize
    guard logicalPageSize.width > 0, logicalPageSize.height > 0 else { return }
    if fit == .width { zoom = max(0.1, (viewport.width - 48) / logicalPageSize.width) }
    if fit == .page {
      zoom = max(
        0.1,
        min(
          (viewport.width - 48) / logicalPageSize.width,
          (viewport.height - 48) / logicalPageSize.height))
    }
    zoom = min(zoom, 5)
    canvas.zoom = zoom
    canvas.resize(in: viewport)
    zoomLabel.stringValue = "\(Int(zoom*100))%"
  }
  private func render() {
    guard info != nil, engineActive, isSelectedTab else { return }
    let backing = window?.backingScaleFactor ?? 2
    var scale = zoom * backing
    let area = logicalPageSize.width * logicalPageSize.height * scale * scale
    if area > 24_000_000 { scale *= sqrt(24_000_000 / area) }
    scale = min(scale, 15_000 / max(logicalPageSize.width, logicalPageSize.height))
    canvas.interactionEnabled = false
    spinner.startAnimation(nil)
    engine.render(
      page: currentPage,
      pixels: CGSize(
        width: ceil(logicalPageSize.width * scale), height: ceil(logicalPageSize.height * scale)))
  }
  @objc private func viewportChanged() {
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
  }
  @objc func previousPage(_ sender: Any? = nil) { go(to: currentPage - 1) }
  @objc func nextPage(_ sender: Any? = nil) { go(to: currentPage + 1) }
  @objc private func pageEntered() {
    if let page = Int(pageField.stringValue) { go(to: page - 1) }
    pageField.stringValue = String(currentPage + 1)
    sizePageField()
    window?.makeFirstResponder(canvas)
  }
  @objc func focusPage(_ sender: Any? = nil) {
    window?.makeFirstResponder(pageField)
    pageField.selectText(nil)
  }
  @objc func zoomIn(_ sender: Any? = nil) {
    fit = .manual
    fitPicker.selectItem(at: 3)
    zoom = min(5, zoom * 1.2)
    layoutPage()
    render()
  }
  @objc func zoomOut(_ sender: Any? = nil) {
    fit = .manual
    fitPicker.selectItem(at: 3)
    zoom = max(0.15, zoom / 1.2)
    layoutPage()
    render()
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
    guard let window, let group = window.tabGroup else { return true }
    return group.selectedWindow === window
  }
  func windowDidBecomeKey(_ notification: Notification) {
    onActivated?()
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
  }
  func windowDidResignKey(_ notification: Notification) {
    DispatchQueue.main.async { [weak self] in
      guard let self, !isSelectedTab else { return }
      engineActive = false
      resizeWork?.cancel()
      searchWork?.cancel()
      engine.setActive(false)
      canvas.image = nil
      canvas.interactionEnabled = false
    }
  }
  func windowWillClose(_ notification: Notification) {
    timer?.invalidate()
    resizeWork?.cancel()
    searchWork?.cancel()
    engine.shutdown { [self] in onClosed?(self) }
  }
  func controlTextDidChange(_ notification: Notification) {
    if notification.object as? NSTextField === pageField {
      sizePageField()
      return
    }
    guard notification.object as? NSSearchField === searchField else { return }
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
    revealSearchPanel()
    window?.makeFirstResponder(searchField)
    searchField.selectText(nil)
  }
  @objc private func searchSubmitted() {
    if let event = NSApp.currentEvent, event.type == .keyDown, event.characters == "\r" {
      nextMatch()
    }
  }
  @objc private func caseChanged() { beginSearch() }
  func search(_ query: String, matchCase: Bool = false, completion: (() -> Void)? = nil) {
    revealSearchPanel()
    searchField.stringValue = query
    window?.makeFirstResponder(searchField)
    caseButton.state = matchCase ? .on : .off
    searchCompletion = completion
    beginSearch()
  }
  private func beginSearch() {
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
    previousResult.isEnabled = !searchHits.isEmpty
    nextResult.isEnabled = !searchHits.isEmpty
    if searchHits.indices.contains(selectedHit) {
      searchResults.selectRowIndexes(IndexSet(integer: selectedHit), byExtendingSelection: false)
      searchResults.scrollRowToVisible(selectedHit)
    }
    if searchHits.isEmpty {
      resultLabel.stringValue =
        searchComplete ? (searchField.stringValue.isEmpty ? "" : "No results") : "Searching…"
    } else {
      resultLabel.stringValue =
        "\(selectedHit+1)/\(searchHits.count)" + (searchLimited ? "+" : searchComplete ? "" : "…")
    }
  }
  @objc func nextMatch(_ sender: Any? = nil) {
    guard !searchHits.isEmpty else { return }
    selectedHit = (selectedHit + 1) % searchHits.count
    showSearchHit()
  }
  @objc func previousMatch(_ sender: Any? = nil) {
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
    guard info != nil else { return }
    let alert = NSAlert()
    alert.messageText = "Add Bookmark"
    alert.addButton(withTitle: "Add")
    alert.addButton(withTitle: "Cancel")
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
    field.stringValue = "Page \(currentPage+1)"
    alert.accessoryView = field
    alert.beginSheetModal(for: window!) { [weak self] response in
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
    guard sidebarTabs.selectedSegment == 1, bookmarks.indices.contains(row), let window else { return }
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
  @objc func saveDocument(_ sender: Any? = nil) { saveCopy() }
  private func saveCopy(completion: (() -> Void)? = nil, cancelled: (() -> Void)? = nil) {
    guard let info else { return }
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.pdf]
    panel.nameFieldStringValue =
      info.url.deletingPathExtension().lastPathComponent + " - edited.pdf"
    panel.title = "Save a Copy"
    panel.beginSheetModal(for: window!) { [weak self] response in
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
    window?.makeKeyAndOrderFront(nil)
    let alert = NSAlert()
    alert.messageText = "Save changes?"
    alert.informativeText = "Unsaved changes will be lost."
    alert.addButton(withTitle: "Save Copy…")
    alert.addButton(withTitle: "Discard Changes")
    alert.addButton(withTitle: "Cancel")
    alert.beginSheetModal(for: window!) { [weak self] response in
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
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if suppressClose { return true }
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
    alert.beginSheetModal(for: window!) { response in
      if response == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
  }
  func showError(_ text: String) {
    spinner.stopAnimation(nil)
    let alert = NSAlert()
    alert.messageText = text
    alert.beginSheetModal(for: window!)
  }
  func snapshot(to url: URL) throws {
    guard let view = window?.contentView?.superview,
      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
    else { return }
    view.cacheDisplay(in: view.bounds, to: rep)
    if let data = rep.representation(using: .png, properties: [:]) { try data.write(to: url) }
  }
}
