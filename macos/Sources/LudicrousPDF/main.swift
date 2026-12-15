import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSMenuItemValidation {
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
  private var activeReader: ReaderWindow? {
    (NSApp.keyWindow?.windowController as? ReaderWindow) ?? lastActive ?? readers.first
  }
  private func makeReader() -> ReaderWindow {
    let reader = ReaderWindow()
    readers.append(reader)
    reader.onActivated = { [weak self, weak reader] in self?.lastActive = reader }
    reader.onOpenURLs = { [weak self, weak reader] urls in self?.openURLs(urls, relativeTo: reader)
    }
    reader.onDroppedURLs = { [weak self, weak reader] urls in
      self?.openURLs(urls, relativeTo: reader, newTabs: true)
    }
    reader.onClosed = { [weak self] closed in self?.readers.removeAll { $0 === closed } }
    reader.onDocumentOpened = { [weak self] url in
      guard let self else { return }
      recentDocuments.record(url)
      if startupPending > 0 {
        startupPending -= 1
        if startupPending == 0 { runStartupActions() }
      }
    }
    return reader
  }
  func applicationDidFinishLaunching(_ notification: Notification) {
    if CommandLine.arguments.contains("--snapshot") {
      var preview: [String: Any] = [:]
      if let value = argument("--preview-appearance") { preview["LudicrousPDF.Settings.appearance"] = value }
      if let value = argument("--preview-font") { preview["LudicrousPDF.Settings.fontFamily"] = value }
      if let value = argument("--preview-size").flatMap(Double.init) { preview["LudicrousPDF.Settings.fontSize"] = value }
      UserDefaults.standard.setVolatileDomain(preview, forName: UserDefaults.argumentDomain)
    }
    AppSettings.migrateLegacyPreferences()
    AppSettings.shared.applyAppearance()
    NotificationCenter.default.addObserver(
      self, selector: #selector(settingsChanged), name: AppSettings.changed, object: nil)
    let reader = makeReader()
    lastActive = reader
    buildMenu()
    reader.showWindow(nil)
    updater.hasUnsavedDocuments = { [weak self] in self?.readers.contains(where: { $0.isDirty }) ?? false }
    updater.start()
    NSApp.activate(ignoringOtherApps: true)
    let args = CommandLine.arguments
    if args.contains("--tab-smoke") {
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
    }
  }
  private func openURLs(_ urls: [URL], relativeTo base: ReaderWindow? = nil, newTabs: Bool = false) {
    var anchor = base ?? activeReader
    for url in urls {
      let target: ReaderWindow
      if !newTabs, let empty = readers.first(where: { $0.info == nil && !$0.isOpening }) {
        target = empty
      } else {
        target = makeReader()
        if let window = anchor?.window { window.addTabbedWindow(target.window!, ordered: .above) }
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
    let documents = readers.filter { $0.window?.isVisible == true || $0.info != nil }
    guard !documents.isEmpty else { return .terminateNow }
    confirmQuit(documents, index: 0)
    return .terminateLater
  }
  private func confirmQuit(_ documents: [ReaderWindow], index: Int) {
    guard index < documents.count else {
      var remaining = documents.count
      for reader in documents {
        reader.engine.shutdown {
          remaining -= 1
          if remaining == 0 { NSApp.reply(toApplicationShouldTerminate: true) }
        }
      }
      return
    }
    let reader = documents[index]
    // A closed tab already confirmed its edits and is tearing down its engine.
    if reader.window?.isVisible == false && reader.window?.tabGroup == nil {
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
    let app = menu("Ludicrous PDF")
    add(app, "About Ludicrous PDF", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
    app.addItem(.separator())
    add(app, "Settings…", #selector(showSettings), ",", target: self)
    add(app, "Check for Updates…", #selector(AppUpdater.checkForUpdates(_:)), target: updater)
    app.addItem(.separator())
    add(app, "Hide Ludicrous PDF", #selector(NSApplication.hide(_:)), "h")
    app.addItem(.separator())
    add(app, "Quit Ludicrous PDF", #selector(NSApplication.terminate(_:)), "q")
    let file = menu("File")
    command(file, "Open…", #selector(ReaderWindow.openDocument(_:)), "o")
    add(file, "New Tab", #selector(newTab(_:)), "t", target: self)
    let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
    recentMenu.delegate = self
    recentMenu.autoenablesItems = false
    recentItem.submenu = recentMenu
    file.addItem(recentItem)
    updateRecentMenu()
    command(file, "Save Copy…", #selector(ReaderWindow.saveDocument(_:)), "s")
    file.addItem(.separator())
    add(file, "Close Tab", #selector(NSWindow.performClose(_:)), "w")
    let edit = menu("Edit")
    add(edit, "Undo", #selector(undo(_:)), "z", target: self)
    add(edit, "Redo", #selector(redo(_:)), "z", [.command, .shift], target: self)
    edit.addItem(.separator())
    add(edit, "Cut", #selector(NSText.cut(_:)), "x")
    add(edit, "Copy", #selector(NSText.copy(_:)), "c")
    add(edit, "Paste", #selector(NSText.paste(_:)), "v")
    add(edit, "Select All", #selector(NSText.selectAll(_:)), "a")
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
    command(view, "Rotate Left", #selector(ReaderWindow.rotateLeft(_:)), "l", [.command, .shift])
    command(view, "Rotate Right", #selector(ReaderWindow.rotateRight(_:)), "r", [.command, .shift])
    command(view, "Reset Rotation", #selector(ReaderWindow.resetRotation(_:)))
    view.addItem(.separator())
    command(view, "Previous Page", #selector(ReaderWindow.previousPage(_:)), "[")
    command(view, "Next Page", #selector(ReaderWindow.nextPage(_:)), "]")
    command(view, "Go to Page…", #selector(ReaderWindow.focusPage(_:)), "l")
    let bookmarks = menu("Bookmarks")
    command(bookmarks, "Add Bookmark…", #selector(ReaderWindow.addBookmark(_:)), "d")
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
  @objc private func readerCommand(_ sender: NSMenuItem) {
    guard let command = sender.representedObject as? String, let reader = activeReader else {
      return
    }
    NSApp.sendAction(Selector(command), to: reader, from: sender)
  }
  func validateMenuItem(_ item: NSMenuItem) -> Bool {
    if let command = item.representedObject as? String {
      if command == "openDocument:" { return true }
      return activeReader?.validateCommand(command, item: item) ?? false
    }
    return true
  }
  @objc private func undo(_ sender: Any?) { activeReader?.engine.edit(.undo) }
  @objc private func showSettings() {
    settingsWindow.showWindow(nil)
    settingsWindow.window?.makeKeyAndOrderFront(nil)
  }
  @objc private func settingsChanged() { AppSettings.shared.applyAppearance() }
  @objc private func redo(_ sender: Any?) { activeReader?.engine.edit(.redo) }
  @objc private func newTab(_ sender: Any?) {
    let anchor = activeReader
    let reader = makeReader()
    anchor?.window?.addTabbedWindow(reader.window!, ordered: .above)
    reader.showWindow(nil)
    reader.window?.makeKeyAndOrderFront(nil)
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
  private func runStartupActions() {
    let args = CommandLine.arguments
    guard args.contains("--snapshot") || args.contains("--tab-smoke") || args.contains("--search")
    else { return }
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
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
      do {
        if CommandLine.arguments.contains("--settings"),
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
    reader.engine.edit(.selectAll)
    reader.canvas.insertText(
      "Ludicrous PDF UI Test", replacementRange: NSRange(location: NSNotFound, length: 0))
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
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
