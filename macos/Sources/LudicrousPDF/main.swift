import AppKit
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
  private struct SavedReader: Codable {
    var path: String
    var position: TandemPosition
    var sidebar: Bool
    var group: Int
    var selected: Bool
    var selectedInGroup: Bool
    var workspace: UUID?
    var side: Int?
    var collapsed: Int?
  }
  private var savesSession: Bool {
    !CommandLine.arguments.contains {
      $0 == "--snapshot" || ($0.hasPrefix("--") && $0.hasSuffix("-smoke")) || $0 == "--tandem-performance"
    }
  }
  private var readers: [ReaderWindow] = []
  private weak var lastActive: ReaderWindow?
  private var pendingURLs: [URL] = []
  private let recentDocuments = RecentDocuments()
  private let recentMenu = NSMenu(title: "Open Recent")
  private var startupPending = 0
  private var heartbeat: Timer?
  private var lastBeat = ProcessInfo.processInfo.systemUptime
  private var maximumStall: Double = 0
  private var switchTimes: [Double] = []
  private lazy var settingsWindow = SettingsWindow()
  private let updater = AppUpdater()
  private var tandemSessions: [UUID: TandemSession] = [:]
  private var tandemSmoke: TandemSmoke?
  private var pageLayoutSmoke: PageLayoutSmoke?
  private var editingSmoke: EditingSmoke?
  private var activeReader: ReaderWindow? {
    let reader = (NSApp.keyWindow?.windowController as? ReaderWindow) ?? lastActive ?? readers.first
    return reader?.tandem?.activeReader ?? reader
  }
  private func makeReader() -> ReaderWindow {
    let reader = ReaderWindow()
    readers.append(reader)
    reader.onOpenPair = { [weak self] in self?.pairTandem() }
    reader.onActivated = { [weak self, weak reader] in self?.lastActive = reader }
    reader.onOpenURLs = { [weak self, weak reader] urls in self?.openURLs(urls, relativeTo: reader)
    }
    reader.onDroppedURLs = { [weak self, weak reader] urls in
      self?.openURLs(urls, relativeTo: reader, newTabs: true)
    }
    reader.onClosePDF = { [weak self] closing in
      guard let self else { return }
      if !readers.contains(where: { $0 !== closing && !$0.isClosing }) {
        let empty = makeReader()
        if let host = closing.window, let window = empty.window {
          host.addTabbedWindow(window, ordered: .above)
        }
        empty.showWindow(nil)
      }
      closing.closeWithoutPrompt()
    }
    reader.onWillClose = { [weak self] closing in
      guard let self, savesSession else { return }
      // Closing the final window can precede applicationShouldTerminate.
      let live = readers.filter { !$0.isClosing }
      if let pair = closing.tandem {
        guard !pair.readers.contains(where: { $0.isClosing }),
              live.allSatisfy({ $0.tandem === pair }) else { return }
      } else if live.count != 1 { return }
      saveSession(live)
    }
    reader.onClosed = { [weak self] closed in self?.readers.removeAll { $0 === closed } }
    reader.onDocumentOpened = { [weak self, weak reader] url in
      guard let self, let reader else { return }
      if reader.launchPosition != nil { return }
      recentDocuments.record(url)
      if reader.tandem == nil && reader.tandemReady == nil { suggestTandem(for: reader, url: url) }
      if startupPending > 0 {
        startupPending -= 1
        if startupPending == 0 { runStartupActions() }
      }
    }
    return reader
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    if CommandLine.arguments.contains("--snapshot") { setbuf(stdout, nil) }
    if CommandLine.arguments.contains("--snapshot") {
      var preview: [String: Any] = [:]
      if let value = argument("--preview-appearance") { preview["LudicrousPDF.Settings.appearance"] = value }
      if let value = argument("--preview-icon") { preview["LudicrousPDF.Settings.appIcon"] = value }
      if let value = argument("--preview-font") { preview["LudicrousPDF.Settings.fontFamily"] = value }
      if let value = argument("--preview-size").flatMap(Double.init) { preview["LudicrousPDF.Settings.fontSize"] = value }
      UserDefaults.standard.setVolatileDomain(preview, forName: UserDefaults.argumentDomain)
    }
    AppSettings.migrateLegacyPreferences()
    settingsChanged()
    NotificationCenter.default.addObserver(
      self, selector: #selector(settingsChanged), name: AppSettings.changed, object: nil)
    let reader = makeReader()
    lastActive = reader
    buildMenu()
    reader.showWindow(nil)
    updater.hasUnsavedDocuments = { [weak self] in
      guard let self else { return false }
      return readers.contains(where: { $0.isDirty || $0.isOpening }) || tandemSessions.values.contains(where: { $0.isExporting })
    }
    updater.start()
    NSApp.activate(ignoringOtherApps: true)
    let args = CommandLine.arguments
    if args.contains("--tab-smoke") || args.contains("--tandem-performance") || args.contains("--tandem-smoke") || args.contains("--page-layout-smoke") {
      lastBeat = ProcessInfo.processInfo.systemUptime
      heartbeat = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
        guard let self else { return }
        let now = ProcessInfo.processInfo.systemUptime
        maximumStall = max(maximumStall, (now - lastBeat - 0.025) * 1000)
        lastBeat = now
      }
    }
    var urls: [URL] = []
    for (index, arg) in args.enumerated() where arg == "--open" && index + 1 < args.count {
      urls.append(URL(fileURLWithPath: args[index + 1]))
    }
    if urls.isEmpty { urls = pendingURLs }
    if urls.isEmpty, args.count > 1, args[1].lowercased().hasSuffix(".pdf") {
      urls = [URL(fileURLWithPath: args[1])]
    }
    if !urls.isEmpty {
      startupPending = urls.count
      if args.contains("--drop-open"), let window = reader.window as? ReaderAppWindow {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects(urls.map { $0 as NSURL })
        precondition(window.acceptPDFDrop(from: pasteboard))
        fputs("Drop check: expected \(urls.count) new tabs, got \(readers.count - 1); original empty: \(reader.info == nil)\n", stderr)
        precondition(readers.count == urls.count + 1 && reader.info == nil)
        print("PASS dropped PDFs create new tabs and preserve the original tab")
      } else {
        openURLs(urls, relativeTo: reader)
      }
    } else if args.contains("--snapshot") {
      capture(reader)
    } else if savesSession {
      restoreSession(in: reader)
    }
  }

  private func saveSession(_ documents: [ReaderWindow]) {
    guard savesSession, AppSettings.shared.reopenPDFs else { return }
    let active = activeReader
    var saved: [SavedReader] = []
    var visited = Set<ObjectIdentifier>()
    var group = 0
    for reader in documents {
      let windows = reader.window?.tabbedWindows ?? []
      let tabs = windows.compactMap { $0.windowController as? ReaderWindow }
      for tab in (tabs.isEmpty ? [reader] : tabs) {
        guard documents.contains(where: { $0 === tab }),
              visited.insert(ObjectIdentifier(tab)).inserted, let url = tab.info?.url else { continue }
        let pair = tab.tandem
        saved.append(SavedReader(path: url.standardizedFileURL.path, position: tab.sessionPosition,
          sidebar: tab.contentsVisible, group: group, selected: tab === active,
          selectedInGroup: tab.window?.tabGroup?.selectedWindow === tab.window,
          workspace: pair?.workspace.id, side: pair?.index(of: tab), collapsed: pair?.collapsed))
      }
      group += 1
    }
    AppSettings.shared.sessionData = saved.isEmpty ? nil : (try? JSONEncoder().encode(Array(saved.prefix(32))))
  }

  private func restoreSession(in first: ReaderWindow) {
    guard let data = AppSettings.shared.sessionData, data.count <= 2_000_000 else { return }
    TandemStore.io.async { [weak self, weak first] in
      guard let saved = try? JSONDecoder().decode([SavedReader].self, from: data), saved.count <= 32 else { return }
      let available = saved.filter { item in
        let url = URL(fileURLWithPath: item.path)
        guard item.path.hasPrefix("/"), url.pathExtension.lowercased() == "pdf",
              (0...3).contains(item.position.rotation), item.position.zoom.isFinite,
              item.position.zoom > 0, item.position.zoom <= 100 else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      }
      let store = TandemStore.shared
      var pairs: [UUID: TandemWorkspace] = [:]
      for item in available where item.side == 0 {
        guard let id = item.workspace,
              let other = available.first(where: { $0.workspace == id && $0.side == 1 }),
              var workspace = try? store.load(store.root.appendingPathComponent(id.uuidString + ".tandem")),
              workspace.id == id, workspace.documents.count == 2,
              workspace.documents.map(\.path) == [item.path, other.path] else { continue }
        workspace.positions = [item.position, other.position]
        pairs[id] = workspace
      }
      let workspaces = pairs
      DispatchQueue.main.async {
        guard let self, let first, !first.isClosing, first.info == nil, !first.isOpening,
              self.readers.count == 1, AppSettings.shared.reopenPDFs else { return }
        self.reopen(available, workspaces: workspaces, in: first)
      }
    }
  }

  private func reopen(_ entries: [SavedReader], workspaces: [UUID: TandemWorkspace], in first: ReaderWindow) {
    var anchors: [Int: NSWindow] = [:]
    var groupSelections: [NSWindow] = []
    weak var selected: ReaderWindow?
    var usedFirst = false
    for entry in entries {
      let workspace = entry.workspace.flatMap { workspaces[$0] }
      if workspace != nil && entry.side == 1 { continue }
      let reader = usedFirst ? makeReader() : first
      usedFirst = true
      let url = URL(fileURLWithPath: entry.path)
      reader.isOpening = true
      reader.launchPosition = entry.position
      if let workspace {
        let rightActive = entries.contains { $0.workspace == workspace.id && $0.side == 1 && $0.selected }
        if rightActive || entry.selected { selected = reader }
        reader.window?.tabbingMode = .disallowed
        reader.tandemReady = { [weak self, weak reader] in
          guard let self, let reader, !reader.isClosing else { return }
          reader.tandemReady = nil
          let urls = workspace.documents.map { URL(fileURLWithPath: $0.path) }
          self.installWorkspace(workspace, urls: urls, primary: reader) { session in
            session.activate(session.readers[rightActive ? 1 : 0])
            if let hidden = entry.collapsed, (0...1).contains(hidden) { session.collapse(hidden) }
            if rightActive || entry.selected {
              session.activeReader.presentationWindow?.makeKeyAndOrderFront(nil)
            } else {
              let active = selected?.tandem?.activeReader ?? selected
              active?.presentationWindow?.makeKeyAndOrderFront(nil)
            }
          }
        }
      } else {
        if entry.selected { selected = reader }
        if let window = reader.window {
          if let anchor = anchors[entry.group] { anchor.addTabbedWindow(window, ordered: .above) }
          anchors[entry.group] = window
          if entry.selectedInGroup { groupSelections.append(window) }
        }
        reader.setContentsVisible(entry.sidebar)
      }
      reader.showWindow(nil)
      reader.open(url)
    }
    for window in groupSelections { window.tabGroup?.selectedWindow = window }
    (selected ?? first).window?.makeKeyAndOrderFront(nil)
  }
  private func openURLs(_ urls: [URL], relativeTo base: ReaderWindow? = nil, newTabs: Bool = false) {
    var anchor = base ?? activeReader
    for url in urls {
      if ["tandem", "tandempdf"].contains(url.pathExtension.lowercased()) { importTandem(url, using: anchor); continue }
      let target: ReaderWindow
      if !newTabs, let empty = readers.first(where: { $0.info == nil && !$0.isOpening && $0.tandem == nil }) {
        target = empty
      } else {
        target = makeReader()
        if let window = anchor?.presentationWindow { window.addTabbedWindow(target.window!, ordered: .above) }
      }
      target.isOpening = true
      target.showWindow(nil)
      target.window?.makeKeyAndOrderFront(nil)
      target.open(url)
      anchor = target
    }
  }
  func application(_ sender: NSApplication, open urls: [URL]) {
    if readers.isEmpty { pendingURLs.append(contentsOf: urls) } else { openURLs(urls) }
  }
  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if let busy = tandemSessions.values.first(where: { $0.isExporting }) {
      busy.activeReader.showError("Wait for the Tandem export to finish before quitting."); return .terminateCancel
    }
    for session in tandemSessions.values { session.saveNow() }
    let documents = readers.filter { !$0.isClosing && ($0.window?.isVisible == true || $0.info != nil) }
    guard !documents.isEmpty else { return .terminateNow }
    confirmQuit(documents, index: 0)
    return .terminateLater
  }
  private func confirmQuit(_ documents: [ReaderWindow], index: Int) {
    guard index < documents.count else {
      saveSession(documents.filter { !$0.isClosing })
      var remaining = documents.count
      for reader in documents {
        reader.engine.shutdown {
          remaining -= 1
          if remaining == 0 {
            TandemStore.io.async { RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) { NSApp.reply(toApplicationShouldTerminate: true) } }
          }
        }
      }
      return
    }
    let reader = documents[index]
    // A closed tab already confirmed its edits and is tearing down its engine.
    if reader.isClosing {
      confirmQuit(documents, index: index + 1)
      return
    }
    reader.confirmCanLeave(cancelled: { NSApp.reply(toApplicationShouldTerminate: false) }) {
      [self] in
      confirmQuit(documents, index: index + 1)
    }
  }
  private func buildMenu() {
    let bar = NSMenu()
    func menu(_ title: String) -> NSMenu {
      let item = NSMenuItem()
      item.title = title
      let submenu = NSMenu(title: title)
      item.submenu = submenu
      bar.addItem(item)
      return submenu
    }
    func add(
      _ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
      _ modifiers: NSEvent.ModifierFlags = .command, target: AnyObject? = nil
    ) {
      let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.target = target
      menu.addItem(item)
    }
    func command(
      _ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "",
      _ modifiers: NSEvent.ModifierFlags = .command
    ) {
      let item = NSMenuItem(title: title, action: #selector(readerCommand(_:)), keyEquivalent: key)
      item.keyEquivalentModifierMask = modifiers
      item.target = self
      item.representedObject = NSStringFromSelector(action)
      menu.addItem(item)
    }
    let app = menu(AppIdentity.name)
    add(app, "About \(AppIdentity.name)", #selector(showAbout), target: self)
    app.addItem(.separator())
    add(app, "Settings…", #selector(showSettings), ",", target: self)
    add(app, "Check for Updates…", #selector(AppUpdater.checkForUpdates(_:)), target: updater)
    app.addItem(.separator())
    add(app, "Hide \(AppIdentity.name)", #selector(NSApplication.hide(_:)), "h")
    app.addItem(.separator())
    add(app, "Quit \(AppIdentity.name)", #selector(NSApplication.terminate(_:)), "q")
    let file = menu("File")
    command(file, "Open…", #selector(ReaderWindow.openDocument(_:)), "o")
    add(file, "New Tab", #selector(newWindowForTab(_:)), "t", target: self)
    let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
    recentMenu.delegate = self
    recentMenu.autoenablesItems = false
    recentItem.submenu = recentMenu
    file.addItem(recentItem)
    updateRecentMenu()
    command(file, "Save Copy…", #selector(ReaderWindow.saveDocument(_:)), "s")
    file.addItem(.separator())
    add(file, "Close PDF", #selector(closePDF(_:)), "w", target: self)
    let edit = menu("Edit")
    add(edit, "Undo", #selector(PageCanvas.undo(_:)), "z")
    add(edit, "Redo", #selector(PageCanvas.redo(_:)), "z", [.command, .shift])
    edit.addItem(.separator())
    add(edit, "Cut", #selector(NSText.cut(_:)), "x")
    add(edit, "Copy", #selector(NSText.copy(_:)), "c")
    add(edit, "Paste", #selector(NSText.paste(_:)), "v")
    add(edit, "Paste and Match Style", #selector(PageCanvas.pasteAsPlainText(_:)), "v", [.command, .option, .shift])
    add(edit, "Delete", #selector(PageCanvas.delete(_:)))
    edit.addItem(.separator())
    add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
    add(edit, "Deselect", #selector(PageCanvas.clearTextSelection(_:)), "a", [.command, .shift])
    command(edit, "Copy Page Text", #selector(ReaderWindow.copyPageText(_:)))
    command(edit, "Search Selection", #selector(ReaderWindow.searchSelection(_:)), "e")
    command(edit, "Search in Browser", #selector(ReaderWindow.searchInBrowser(_:)))
    edit.addItem(.separator())
    command(edit, "Find…", #selector(ReaderWindow.focusSearch(_:)), "f")
    command(edit, "Find Next", #selector(ReaderWindow.nextMatch(_:)), "g")
    command(
      edit, "Find Previous", #selector(ReaderWindow.previousMatch(_:)), "g", [.command, .shift])
    let view = menu("View")
    command(view, "Sidebar", #selector(ReaderWindow.toggleSidebar(_:)), "s", [.command, .control])
    view.addItem(.separator())
    command(view, "Zoom In", #selector(ReaderWindow.zoomIn(_:)), "+")
    command(view, "Zoom Out", #selector(ReaderWindow.zoomOut(_:)), "-")
    command(view, "Actual Size", #selector(ReaderWindow.actualSize(_:)), "0")
    command(view, "Fit Width", #selector(ReaderWindow.fitWidth(_:)))
    command(view, "Fit Page", #selector(ReaderWindow.fitPage(_:)))
    view.addItem(.separator())
    command(view, "Single", #selector(ReaderWindow.singlePageMode(_:)))
    command(view, "Continuous", #selector(ReaderWindow.continuousPageMode(_:)))
    view.addItem(.separator())
    command(view, "Facing Pages", #selector(ReaderWindow.toggleFacingPages(_:)))
    view.addItem(.separator())
    command(view, "Rotate Left", #selector(ReaderWindow.rotateLeft(_:)), "l", [.command, .shift])
    command(view, "Rotate Right", #selector(ReaderWindow.rotateRight(_:)), "r", [.command, .shift])
    command(view, "Reset Rotation", #selector(ReaderWindow.resetRotation(_:)))
    view.addItem(.separator())
    command(view, "Back", #selector(ReaderWindow.historyBack(_:)), "[")
    command(view, "Forward", #selector(ReaderWindow.historyForward(_:)), "]")
    command(view, "Previous Page", #selector(ReaderWindow.previousPage(_:)))
    command(view, "Next Page", #selector(ReaderWindow.nextPage(_:)))
    command(view, "Go to Page…", #selector(ReaderWindow.focusPage(_:)), "l")
    let bookmarks = menu("Bookmarks")
    command(bookmarks, "Add Bookmark…", #selector(ReaderWindow.addBookmark(_:)), "d")
    let annotate = menu("Annotate")
    command(annotate, "Highlight Selection", #selector(ReaderWindow.highlightSelection(_:)), "h", [.command, .shift])
    command(annotate, "Add Note…", #selector(ReaderWindow.annotateSelection(_:)), "n", [.command, .shift])
    annotate.addItem(.separator())
    command(annotate, "Edit Note…", #selector(ReaderWindow.editSelectedAnnotation(_:)))
    command(annotate, "Delete Annotation", #selector(ReaderWindow.deleteSelectedAnnotation(_:)))
    let tandemMenu = menu("Tandem")
    add(tandemMenu, "Open Tandem…", #selector(pairTandem), target: self)
    add(tandemMenu, "Open Tandem File…", #selector(openTandem), target: self)
    tandemMenu.addItem(.separator())
    add(tandemMenu, "Side by Side", #selector(tandemSplit), target: self)
    add(tandemMenu, "Separate Windows", #selector(tandemWindows), target: self)
    add(tandemMenu, "Switch PDF", #selector(tandemSwitch), "j", target: self)
    tandemMenu.addItem(.separator())
    add(tandemMenu, "Link Selected Passage", #selector(tandemLink), target: self)
    add(tandemMenu, "Link This Page", #selector(tandemLinkPage), target: self)
    add(tandemMenu, "Connect to Current Selection or Page", #selector(tandemConnect), target: self)
    add(tandemMenu, "Back to Previous Passage", #selector(tandemBack), "[", [.command, .option], target: self)
    add(tandemMenu, "Links & Notes…", #selector(tandemNotes), target: self)
    tandemMenu.addItem(.separator())
    add(tandemMenu, "Save Workspace As…", #selector(saveTandem), target: self)
    add(tandemMenu, "Export Tandem…", #selector(exportTandem), target: self)
    add(tandemMenu, "Open PDFs Independently", #selector(tandemIndependent), target: self)
    let window = menu("Window")
    add(window, "Minimize", #selector(NSWindow.miniaturize(_:)), "m")
    add(window, "Zoom", #selector(NSWindow.zoom(_:)))
    window.addItem(.separator())
    add(window, "Show Tab Bar", #selector(NSWindow.toggleTabBar(_:)))
    add(window, "Next Tab", #selector(NSWindow.selectNextTab(_:)), "]", [.command, .shift])
    add(window, "Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), "[", [.command, .shift])
    NSApp.windowsMenu = window
    NSApp.mainMenu = bar
  }
  @objc private func closePDF(_ sender: Any?) {
    guard let window = NSApp.keyWindow else { return }
    if let reader = window.windowController as? ReaderWindow {
      (reader.tandem?.activeReader ?? reader).closePDF()
    } else {
      window.performClose(sender)
    }
  }
  @objc private func readerCommand(_ sender: NSMenuItem) {
    guard let command = sender.representedObject as? String, let reader = activeReader else {
      return
    }
    NSApp.sendAction(Selector(command), to: reader, from: sender)
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if let action = item.action {
      if action == #selector(closePDF(_:)) {
        guard let window = NSApp.keyWindow else { return false }
        if let reader = window.windowController as? ReaderWindow {
          item.title = "Close PDF"
          return (reader.tandem?.activeReader ?? reader).canClosePDF
        }
        item.title = "Close Window"
        return window.styleMask.contains(.closable)
      }
      if action == #selector(pairTandem) { return activeReader?.tandem == nil && activeReader?.isOpening != true }
      let tandemActions: [Selector] = [#selector(tandemSplit), #selector(tandemWindows),
        #selector(tandemSwitch), #selector(tandemLink), #selector(tandemLinkPage), #selector(tandemConnect),
        #selector(tandemBack), #selector(tandemNotes), #selector(saveTandem), #selector(exportTandem), #selector(tandemIndependent)]
      if tandemActions.contains(action) {
        guard let session = activeReader?.tandem else { return false }
        if session.isSettingUp { return action == #selector(tandemIndependent) || action == #selector(tandemSwitch) }
        if action == #selector(tandemConnect) { return session.hasPendingLink }
        if action == #selector(tandemSplit) { item.state = session.workspace.layout == .split ? .on : .off }
        if action == #selector(tandemWindows) { item.state = session.workspace.layout == .windows ? .on : .off }
        return true
      }
    }
    if let command = item.representedObject as? String {
      if command == "openDocument:" { return true }
      return activeReader?.validateCommand(command, item: item) ?? false
    }
    return true
  }
  @objc private func showSettings() {
    settingsWindow.showWindow(nil)
    settingsWindow.window?.makeKeyAndOrderFront(nil)
  }
  @objc private func showAbout() {
    var options: [NSApplication.AboutPanelOptionKey: Any] = [
      .applicationVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      .version: "",
    ]
    options[.applicationIcon] = AppSettings.shared.appIcon.image
    NSApp.orderFrontStandardAboutPanel(options: options)
  }
  private var appliedIcon: AppSettings.AppIcon?
  @objc private func settingsChanged() {
    AppSettings.shared.applyAppearance()
    let icon = AppSettings.shared.appIcon
    guard icon != appliedIcon else { return }
    let preview = Bundle.main.infoDictionary?["LudicrousBuildConfiguration"] as? String == "debug"
    if preview || icon == .rainbow {
      NSApp.applicationIconImage = icon.dockImage
    } else if appliedIcon != nil {
      NSApp.applicationIconImage = nil // Restore the system-sized release icon.
    }
    appliedIcon = icon
  }
  @objc func newWindowForTab(_ sender: Any?) {
    let host = activeReader?.presentationWindow
    let reader = makeReader()
    guard let window = reader.window else { return }
    // Restored Tandem windows opt out of automatic grouping during launch.
    if host?.tabbingMode == .disallowed { host?.tabbingMode = .preferred }
    host?.addTabbedWindow(window, ordered: .above)
    reader.showWindow(nil)
    window.tabGroup?.selectedWindow = window
    window.makeKeyAndOrderFront(nil)
  }
  func menuNeedsUpdate(_ menu: NSMenu) { if menu === recentMenu { updateRecentMenu() } }
  private func updateRecentMenu() {
    recentMenu.removeAllItems()
    let urls = recentDocuments.urls
    if urls.isEmpty {
      let empty = NSMenuItem(title: "No Recent PDFs", action: nil, keyEquivalent: "")
      empty.isEnabled = false
      recentMenu.addItem(empty)
    }
    for url in urls {
      let duplicate = urls.filter { $0.lastPathComponent == url.lastPathComponent }.count > 1
      let title =
        url.lastPathComponent
        + (duplicate ? " — \(url.deletingLastPathComponent().lastPathComponent)" : "")
      let item = NSMenuItem(title: title, action: #selector(openRecent(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = url
      item.toolTip = url.path
      item.isEnabled = FileManager.default.isReadableFile(atPath: url.path)
      recentMenu.addItem(item)
    }
    recentMenu.addItem(.separator())
    let clear = NSMenuItem(
      title: "Clear Menu", action: #selector(clearRecent(_:)), keyEquivalent: "")
    clear.target = self
    clear.isEnabled = !urls.isEmpty
    recentMenu.addItem(clear)
  }
  @objc private func openRecent(_ sender: NSMenuItem) {
    if let url = sender.representedObject as? URL { openURLs([url]) }
  }
  @objc private func clearRecent(_ sender: Any?) {
    recentDocuments.clear()
    updateRecentMenu()
  }

  // Native-app smoke runs use the same tab, search, input, and render paths as the UI.
  private func argument(_ flag: String) -> String? {
    let args = CommandLine.arguments
    guard let i = args.firstIndex(of: flag), i + 1 < args.count else { return nil }
    return args[i + 1]
  }
  private func checkPDFClose(_ session: TandemSession, side: Int) {
    let target = session.readers[side], survivor = session.readers[1 - side]
    let page = survivor.currentPage
    func close(_ reader: ReaderWindow, keyboard: Bool, then: @escaping () -> Void) {
      let previous = reader.onClosed
      reader.onClosed = { closed in
        previous?(closed)
        closed.onClosed = nil
        DispatchQueue.main.async(execute: then)
      }
      let window = reader.presentationWindow!
      window.makeKeyAndOrderFront(nil)
      if keyboard {
        reader.tandem?.activate(reader)
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: "w", charactersIgnoringModifiers: "w", isARepeat: false, keyCode: 13)!
        precondition(NSApp.mainMenu!.performKeyEquivalent(with: event))
      } else {
        let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        let menu = reader.canvas.menu(for: event)!
        let index = menu.indexOfItem(withTitle: "Close PDF")
        precondition(index >= 0)
        menu.performActionForItem(at: index)
      }
    }
    close(target, keyboard: side == 0) { [self] in
      precondition(tandemSessions.isEmpty && survivor.tandem == nil && !survivor.canvas.hasPartner)
      precondition(survivor.currentPage == page && survivor.window?.isVisible == true && activeReader === survivor)
      print("PASS closing one Tandem PDF keeps its partner active in single mode")
      close(survivor, keyboard: side != 0) { [self] in
        precondition(readers.count == 1 && readers[0].info == nil && readers[0].window?.isVisible == true)
        print("PASS closing the last PDF leaves an empty reader")
        NSApp.terminate(nil)
      }
    }
  }
  private func runStartupActions() {
    let args = CommandLine.arguments
    if args.contains("--editing-smoke") {
      let smoke = EditingSmoke(readers: readers, output: URL(fileURLWithPath: argument("--snapshot") ?? "/tmp/editing.png")) { metrics in
        if let data = try? JSONSerialization.data(withJSONObject: metrics), let text = String(data: data, encoding: .utf8) { print("EDITING_METRICS \(text)") }
        NSApp.terminate(nil)
      }
      editingSmoke = smoke; smoke.onIdle = { [weak self] in self?.heartbeat?.invalidate() }; smoke.run(); return
    }
    if args.contains("--page-layout-smoke"), let reader = readers.first {
      let smoke = PageLayoutSmoke(reader: reader, output: URL(fileURLWithPath: argument("--snapshot") ?? "/tmp/page-layouts.png")) { [weak self] metrics in
        var metrics = metrics; metrics["max_main_thread_stall_ms"] = self?.maximumStall ?? 0
        if let data = try? JSONSerialization.data(withJSONObject: metrics), let text = String(data: data, encoding: .utf8) { print("LAYOUT_METRICS \(text)") }
        NSApp.terminate(nil)
      }
      smoke.onIdle = { [weak self] in self?.heartbeat?.invalidate() }
      pageLayoutSmoke = smoke; smoke.run(); return
    }
    if args.contains("--tandem-reopen-smoke") { return }
    guard args.contains("--snapshot") || args.contains("--tab-smoke") || args.contains("--search")
    else { return }
    if let path = argument("--tandem"), let reader = readers.first, reader.tandem == nil {
      createTandem(reader, other: URL(fileURLWithPath: path)) { [weak self] session in
        guard let self else { return }
        let ready = { [weak self] in
          guard let self else { return }
          if let side = argument("--close-pdf-smoke").flatMap(Int.init) {
            if args.contains("--separate-windows") {
              session.onFramesReady = { [weak self, weak session] in
                if let session { self?.checkPDFClose(session, side: side) }
              }
              session.applyLayout(.windows)
            } else { checkPDFClose(session, side: side) }
          } else if args.contains("--tandem-smoke") || args.contains("--tandem-performance") {
            let output = URL(fileURLWithPath: argument("--snapshot") ?? "/tmp/tandem-smoke.png")
            let smoke = TandemSmoke(session: session, full: args.contains("--tandem-smoke"), output: output) { [weak self] metrics in
              var metrics = metrics
              metrics["max_main_thread_stall_ms"] = max(metrics["max_main_thread_stall_ms"] as? Double ?? 0, self?.maximumStall ?? 0)
              metrics["open_pages"] = self?.readers.map { $0.info?.pages ?? 0 } ?? []
              if let data = try? JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys]), let json = String(data: data, encoding: .utf8) { print("TANDEM_METRICS \(json)") }
              if args.contains("--tandem-performance") { NSApp.terminate(nil) }
              else { self?.capture(session.readers[0]) }
            }
            tandemSmoke = smoke
            smoke.onIdle = { [weak self] in self?.heartbeat?.invalidate() }
            smoke.run(query: argument("--search") ?? "dragon")
          } else { capture(session.readers[0]) }
        }
        if session.framesAreReady { ready() } else { session.onFramesReady = ready }
      }
      return
    }
    if args.contains("--tab-smoke") {
      cycleTab(0)
      return
    }
    prepareCapture()
  }
  private func cycleTab(_ step: Int) {
    guard step < max(9, readers.count * 3) else {
      prepareCapture()
      return
    }
    let reader = readers[step % readers.count]
    let start = ProcessInfo.processInfo.systemUptime
    reader.onFirstFrame = { [weak self] in
      guard let self else { return }
      switchTimes.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
      cycleTab(step + 1)
    }
    reader.window?.tabGroup?.selectedWindow = reader.window
    reader.window?.makeKeyAndOrderFront(nil)
    reader.go(to: reader.currentPage)
  }
  private func prepareCapture() {
    let selected = argument("--select-tab").flatMap(Int.init) ?? 0
    guard readers.indices.contains(selected) else { return }
    let reader = readers[selected]
    reader.window?.tabGroup?.selectedWindow = reader.window
    reader.window?.makeKeyAndOrderFront(nil)
    reader.onFirstFrame = { [weak self, weak reader] in
      guard let self, let reader else { return }
      if let output = argument("--ui-smoke") {
        uiFormSmoke(reader, to: URL(fileURLWithPath: output)) { self.finishCapture(reader) }
      } else if let query = argument("--search") {
        reader.search(query, matchCase: CommandLine.arguments.contains("--match-case")) {
          self.finishCapture(reader)
        }
      } else {
        finishCapture(reader)
      }
    }
    if CommandLine.arguments.contains("--rotate-right") { reader.rotateRight() }
    let page = argument("--page").flatMap(Int.init).map { $0 - 1 } ?? reader.currentPage
    reader.go(to: page)
  }
  private func finishCapture(_ reader: ReaderWindow) {
    if CommandLine.arguments.contains("--tab-smoke") {
      let report: [String: Any] = [
        "pages": readers.map { $0.info?.pages ?? 0 },
        "tab_count": readers.first?.window?.tabbedWindows?.count ?? readers.count,
        "tab_switch_ms": switchTimes,
        "max_main_thread_stall_ms": maximumStall, "search_matches": reader.searchMatchCount,
      ]
      if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
        let json = String(data: data, encoding: .utf8)
      {
        print("WORKSPACE_METRICS \(json)")
      }
    }
    capture(reader)
  }
  private func capture(_ reader: ReaderWindow) {
    guard let output = argument("--snapshot") else { return }
    if CommandLine.arguments.contains("--dock-icon-smoke") {
      let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
        bytesPerRow: 0, bitsPerPixel: 0)!
      NSGraphicsContext.saveGraphicsState()
      NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
      NSApp.applicationIconImage.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256))
      NSGraphicsContext.restoreGraphicsState()
      let width = (0..<256).filter { (bitmap.colorAt(x: $0, y: 128)?.alphaComponent ?? 0) >= 0.5 }.count
      print("Dock artwork width", width, "of 256")
      precondition((204...208).contains(width))
      try! bitmap.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
      NSApp.terminate(nil)
      return
    }
    if CommandLine.arguments.contains("--tandem-picker-smoke"), let url = reader.info?.url {
      let matches = [
        TandemStore.Match(id: UUID(), partner: URL(fileURLWithPath: "/West/Map.pdf"), currentOnLeft: false),
        TandemStore.Match(id: UUID(), partner: URL(fileURLWithPath: "/East/Map.pdf"), currentOnLeft: true)]
      let single = TandemPicker(matches: [matches[0]], original: url)
      precondition(single.companions.superview == nil && single.side.selectedSegment == 1)
      let picker = TandemPicker(matches: matches, original: url)
      let alert = NSAlert()
      alert.messageText = "Open in Tandem?"
      alert.accessoryView = picker
      alert.layout()
      picker.layoutSubtreeIfNeeded()
      let popup = picker.companions
      precondition(popup.numberOfItems == 2 && popup.itemTitles[1].contains("East"))
      precondition(popup.frame.width == 320 && picker.bounds.height >= popup.frame.height + picker.side.frame.height)
      precondition(picker.choice.id == matches[0].id && picker.side.selectedSegment == 1)
      popup.menu?.update()
      precondition(popup.item(at: 1)?.isEnabled == true)
      popup.menu?.performActionForItem(at: 1)
      precondition(picker.choice.id == matches[1].id && picker.side.selectedSegment == 0)
      print("PASS single and multiple Tandem choices, duplicate filenames and remembered sides")
      NSApp.terminate(nil)
      return
    }
    if CommandLine.arguments.contains("--new-tab-smoke"), let host = reader.window {
      if let session = reader.tandem {
        host.tabbingMode = .disallowed
        session.activate(session.readers[1])
      }
      let original = reader.info?.url
      let count = readers.count
      for offset in 1...2 {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: NSApp.keyWindow!.windowNumber,
          context: nil, characters: "t", charactersIgnoringModifiers: "t", isARepeat: false, keyCode: 17)!
        NSApp.sendEvent(event)
        precondition(readers.count == count + offset && readers.last?.info == nil)
        let tab = readers.last!.window!
        precondition(host.tabGroup != nil && tab.tabGroup === host.tabGroup)
        precondition(host.tabGroup?.selectedWindow === tab && NSApp.keyWindow === tab)
        guard let button = tab.defaultButtonCell?.controlView as? NSButton, let pane = button.superview else {
          preconditionFailure("Missing Open PDF button")
        }
        pane.layoutSubtreeIfNeeded()
        precondition(button.title == "Open PDF…" && button.frame.size == NSSize(width: 200, height: 60))
        precondition(pane.subviews.compactMap { $0 as? NSButton }.count == 1)
        precondition(pane.hitTest(pane.convert(NSPoint(x: 8, y: 8), to: pane.superview)) === pane)
      }
      precondition(reader.info?.url == original)
      print("PASS Cmd+T opens and selects new empty tabs in the current window")
      NSApp.terminate(nil)
      return
    }
    if CommandLine.arguments.contains("--navigation-smoke"), let window = reader.window {
      precondition((reader.info?.pages ?? 0) >= 10)
      reader.setPageMode(continuous: false, facing: false)
      func press(_ key: String, _ flags: NSEvent.ModifierFlags, _ expected: Int) {
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0)!
        NSApp.sendEvent(event)
        precondition(reader.currentPage + 1 == expected, "Expected page \(expected), got \(reader.currentPage + 1)")
      }
      reader.go(to: 2)
      reader.go(to: 9)
      press("\u{F702}", .command, 3)
      press("\u{F703}", .command, 10)
      press("[", .command, 3)
      press("]", .command, 10)
      press(" ", .shift, 9)
      press(" ", [], 10)
      press("\u{F700}", [], 9)
      press("\u{F701}", [], 10)
      press("\u{F702}", [], 9)
      press("\u{F703}", [], 10)
      print("PASS arrow and space paging and both history shortcut pairs")
    }
    if CommandLine.arguments.contains("--focus-page") { reader.focusPage() }
    if CommandLine.arguments.contains("--click-outside-page"), let window = reader.window {
      reader.focusPage()
      precondition(reader.pageField.currentEditor() != nil, "Page field must be focused")
      for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        if let event = NSEvent.mouseEvent(
          with: type, location: NSPoint(x: 400, y: 400), modifierFlags: [],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        { window.sendEvent(event) }
      }
      precondition(reader.pageField.currentEditor() == nil, "Outside click must end page editing")
      print("PASS outside click clears page field focus")
    }
    reader.showZoomControls(true)
    if CommandLine.arguments.contains("--settings") { showSettings() }
    if CommandLine.arguments.contains("--about") { showAbout() }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      do {
        if CommandLine.arguments.contains("--about"),
          let view = NSApp.keyWindow?.contentView?.superview,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
          view.cacheDisplay(in: view.bounds, to: rep)
          if let data = rep.representation(using: .png, properties: [:]) { try data.write(to: URL(fileURLWithPath: output)) }
        } else if CommandLine.arguments.contains("--settings"),
          let view = self.settingsWindow.window?.contentView?.superview,
          let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
          view.cacheDisplay(in: view.bounds, to: rep)
          if let data = rep.representation(using: .png, properties: [:]) {
            try data.write(to: URL(fileURLWithPath: output))
          }
        } else { try reader.snapshot(to: URL(fileURLWithPath: output)) }
        print("Snapshot: \(output)")
      } catch { fputs("Snapshot failed: \(error)\n", stderr) }
      NSApp.terminate(nil)
    }
  }
  private func uiFormSmoke(_ reader: ReaderWindow, to output: URL, completion: @escaping () -> Void)
  {
    let rect = reader.canvas.pageRect
    let local = NSPoint(
      x: rect.minX + rect.width * 0.4379277578, y: rect.minY + rect.height * 0.0502027631)
    let location = reader.canvas.convert(local, to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(
        with: type, location: location, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: reader.window!.windowNumber,
        context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
      if type == .leftMouseDown {
        reader.canvas.mouseDown(with: event)
      } else {
        reader.canvas.mouseUp(with: event)
      }
    }
    func press(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) {
      let event = NSEvent.keyEvent(with: .keyDown, location: location, modifierFlags: flags,
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: reader.window!.windowNumber,
        context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code)!
      NSApp.sendEvent(event)
    }
    press("a", 0, .command)
    reader.canvas.insertText("Replace me", replacementRange: NSRange(location: NSNotFound, length: 0))
    press("\u{F702}", 123, [.command, .shift])
    reader.engine.selectedText { selection in
      precondition(selection == "Replace me", "Cmd+Shift+Left should select to the start of the line")
    }
    press("\u{F702}", 123, .command)
    press("\u{F703}", 124, [.command, .shift])
    reader.engine.selectedText { selection in
      precondition(selection == "Replace me", "Cmd+Shift+Right should select to the end of the line")
    }
    press("\u{F703}", 124)
    press("a", 0, .command)
    reader.engine.selectedText { selection in
      precondition(selection == "Replace me", "Cmd+A should select only the focused field")
      print("PASS Cmd+A selects the focused field through the Edit menu")
    }
    press("\u{7f}", 51)
    reader.canvas.insertText(
      "Ludicrous PDF UI TestXYZ", replacementRange: NSRange(location: NSNotFound, length: 0))
    // Delete Z, then select XY with Shift-Left and remove the selection.
    press("\u{7f}", 51)
    press("\u{F702}", 123, .shift)
    press("\u{F702}", 123, .shift)
    reader.engine.selectedText { selection in
      precondition(selection == "XY", "Shift-Left should extend the form selection")
    }
    press("\u{7f}", 51)
    let save = {
      reader.engine.save(to: output) { error in
        if let error {
          fputs("UI smoke save failed: \(error)\n", stderr)
          exit(1)
        }
        completion()
      }
    }
    if CommandLine.arguments.contains("--tab-smoke"),
      let other = readers.first(where: { $0 !== reader })
    {
      reader.engine.checkDirty { dirty in
        precondition(dirty, "Form edit should be dirty before switching tabs")
        other.onFirstFrame = {
          reader.onFirstFrame = {
            print("TAB_FORM_STATE_RETURNED")
            save()
          }
          reader.window?.tabGroup?.selectedWindow = reader.window
          reader.window?.makeKeyAndOrderFront(nil)
          reader.go(to: reader.currentPage)
        }
        other.window?.tabGroup?.selectedWindow = other.window
        other.window?.makeKeyAndOrderFront(nil)
        other.go(to: other.currentPage)
      }
    } else {
      save()
    }
  }
}

if CommandLine.arguments.contains("--self-test") {
  do {
    try runSelfTests()
    exit(0)
  } catch {
    fputs("FAIL: \(error)\n", stderr)
    exit(1)
  }
}
extension AppDelegate {
  private func suggestTandem(for reader: ReaderWindow, url: URL, prompt: Bool = true) {
    TandemStore.io.async { [weak self, weak reader] in
      let matches = TandemStore.shared.matches(url)
      DispatchQueue.main.async {
        guard let reader, !reader.isClosing, reader.info?.url == url, reader.tandem == nil else { return }
        reader.showSuggestedTandem(matches, prompt: prompt) { [weak self, weak reader] match, onLeft in
          TandemStore.io.async {
            let result = Result { try TandemStore.shared.workspace(for: match, opening: url, onLeft: onLeft) }
            DispatchQueue.main.async {
              guard let self, let reader, !reader.isClosing, reader.info?.url == url, reader.tandem == nil else { return }
              do {
                let chosen = try result.get()
                self.tandemSessions[chosen.id]?.placeOnLeft(chosen.documents[chosen.leftIndex].id)
                self.openWorkspace(chosen, using: reader)
              } catch { reader.showError(error.localizedDescription) }
            }
          }
        }
      }
    }
  }
  @objc private func pairTandem() {
    let reader = activeReader ?? makeReader()
    guard reader.tandem == nil, !reader.isOpening else { return }
    let workspace = TandemWorkspace(title: "Tandem", documents: [])
    let session = registerWorkspace(workspace, primary: reader)
    reader.showWindow(nil)
    session.applyLayout(.split)
  }
  private func createTandem(_ reader: ReaderWindow, other: URL, completion: ((TandemSession) -> Void)? = nil) {
    guard let source = reader.info?.url, source.standardizedFileURL != other.standardizedFileURL else {
      reader.showError("Choose a different PDF for the partner."); return
    }
    let position = reader.capturePosition()
    TandemStore.io.async { [weak self, weak reader] in
      do {
        let documents = try [source, other].map { try TandemDocument.capture($0) }
        var workspace = TandemWorkspace(title: "\(documents[0].name) + \(documents[1].name)", documents: documents)
        workspace.positions[0] = position
        DispatchQueue.main.async { [weak self, weak reader] in
          guard let self, let reader, !reader.isClosing else { return }
          installWorkspace(workspace, urls: [source, other], primary: reader, completion: completion)
        }
      } catch { DispatchQueue.main.async { reader?.showError(error.localizedDescription) } }
    }
  }
  @objc private func openTandem() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [UTType(exportedAs: "dev.3digit.ludicrouspdf.tandem", conformingTo: .json),
      UTType(exportedAs: "dev.3digit.ludicrouspdf.tandempdf", conformingTo: .package)]
    panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
    if panel.runModal() == .OK, let url = panel.url { importTandem(url, using: activeReader) }
  }
  private func importTandem(_ url: URL, using reader: ReaderWindow?) {
    TandemStore.io.async { [weak self, weak reader] in
      do {
        let workspace = try TandemStore.shared.importWorkspace(url)
        DispatchQueue.main.async { self?.openWorkspace(workspace, using: reader) }
      } catch { DispatchQueue.main.async { self?.activeReader?.showError(error.localizedDescription) } }
    }
  }
  private func openWorkspace(_ original: TandemWorkspace, using reader: ReaderWindow?) {
    if let existing = tandemSessions[original.id] {
      existing.activeReader.presentationWindow?.makeKeyAndOrderFront(nil); return
    }
    TandemStore.io.async { [weak self, weak reader] in
      let urls = original.documents.map { $0.resolve() }
      DispatchQueue.main.async {
        guard let self else { return }
        if let missing = urls.firstIndex(where: { $0 == nil }) {
          let panel = NSOpenPanel(); panel.allowedContentTypes = [.pdf]; panel.prompt = "Locate PDF"
          panel.message = "Locate \(original.documents[missing].name). The Tandem workspace will keep its links and notes."
          guard panel.runModal() == .OK, let located = panel.url else { return }
          TandemStore.io.async { [weak self, weak reader] in
            do {
              var workspace = original
              var document = try TandemDocument.capture(located); document.id = original.documents[missing].id
              workspace.documents[missing] = document
              DispatchQueue.main.async { self?.openWorkspace(workspace, using: reader) }
            } catch { DispatchQueue.main.async { reader?.showError(error.localizedDescription) } }
          }
          return
        }
        var workspace = original
        var resolved = urls.compactMap { $0 }
        if reader?.info?.url.standardizedFileURL == resolved[1].standardizedFileURL {
          workspace.makePrimary(1); resolved.swapAt(0, 1)
        }
        for i in 0..<2 { workspace.documents[i].path = resolved[i].path }
        if let reader, reader.tandem == nil, reader.info?.url.standardizedFileURL == resolved[0].standardizedFileURL {
          self.installWorkspace(workspace, urls: resolved, primary: reader)
        } else {
          let primary = reader.flatMap { $0.info == nil && !$0.isOpening && $0.tandem == nil ? $0 : nil } ?? self.makeReader()
          primary.window?.tabbingMode = .disallowed
          primary.tandemReady = { [weak self, weak primary] in
            guard let self, let primary else { return }
            primary.tandemReady = nil
            installWorkspace(workspace, urls: resolved, primary: primary)
          }
          primary.showWindow(nil); primary.open(resolved[0])
        }
      }
    }
  }
  private func installWorkspace(_ workspace: TandemWorkspace, urls: [URL], primary: ReaderWindow,
    completion: ((TandemSession) -> Void)? = nil) {
    let session = registerWorkspace(workspace, primary: primary)
    let secondary = session.readers[1]
    secondary.tandemReady = { [weak self, weak session] in
      guard let session else { return }
      session.start(); completion?(session)
      if CommandLine.arguments.contains("--tandem-reopen-smoke") {
        let check = { [weak self] in
          let left = session.workspace.leftIndex
          let centers = session.readers.map { reader in
            let scroll = reader.scroll
            return scroll.window!.convertToScreen(scroll.convert(scroll.bounds, to: nil)).midX
          }
          precondition(centers[left] < centers[1 - left], "Tandem must respect the saved side")
          precondition(session.workspace.marks.contains { $0.target != nil })
          precondition(session.workspace.marks.contains { $0.pdfAnnotation })
          session.activeReader.search("dragon", scope: 2) {
            precondition(session.totalSearchMatches > 0)
            print("PASS portable Tandem reopens both PDFs, passage links, notes, and scoped search")
            // Fixture open actions may change form values again. Save scratch
            // copies so the normal quit check does not leave an unattended sheet.
            var remaining = 2
            for (index, reader) in session.readers.enumerated() {
              let scratch = URL(fileURLWithPath: self?.argument("--snapshot") ?? "/tmp/tandem-reopen.png")
                .deletingPathExtension().appendingPathExtension("\(index).saved.pdf")
              reader.engine.save(to: scratch) { error in
                precondition(error == nil)
                remaining -= 1
                if remaining == 0 { self?.capture(session.readers[0]) }
              }
            }
          }
        }
        if session.framesAreReady { check() } else { session.onFramesReady = check }
      }
    }
    secondary.open(urls[1])
  }
  private func registerWorkspace(_ workspace: TandemWorkspace, primary: ReaderWindow) -> TandemSession {
    let secondary = makeReader()
    let session = TandemSession(workspace: workspace, primary: primary, secondary: secondary)
    secondary.embeddedHost = primary
    tandemSessions[workspace.id] = session
    session.onEnd = { [weak self, weak primary, weak secondary] in
      self?.tandemSessions.removeValue(forKey: workspace.id)
      for reader in [primary, secondary].compactMap({ $0 }) {
        if let url = reader.info?.url, !reader.isClosing { self?.suggestTandem(for: reader, url: url, prompt: false) }
      }
    }
    primary.setContentsVisible(false); secondary.setContentsVisible(false)
    return session
  }
  @objc private func tandemSplit() { activeReader?.tandem?.applyLayout(.split) }
  @objc private func tandemWindows() { activeReader?.tandem?.applyLayout(.windows) }
  @objc private func tandemSwitch() { activeReader?.tandem?.switchPDF() }
  @objc private func tandemLink() { activeReader?.tandem?.beginLink() }
  @objc private func tandemLinkPage() { activeReader?.tandem?.beginLink(pageOnly: true) }
  @objc private func tandemConnect() { activeReader?.tandem?.finishLink() }
  @objc private func tandemBack() { activeReader?.tandem?.goBack() }
  @objc private func tandemNotes() { activeReader?.tandem?.showConnections() }
  @objc private func tandemIndependent() { activeReader?.tandem?.openIndependently() }
  @objc private func saveTandem() { activeReader?.tandem?.saveWorkspaceFile() }
  @objc private func exportTandem() { activeReader?.tandem?.exportPackage() }
}

UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 200])
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
