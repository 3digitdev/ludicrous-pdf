import AppKit

final class SettingsWindow: NSWindowController {
  private let settings = AppSettings.shared
  private let appearance = NSPopUpButton()
  private let appIcon = NSPopUpButton()
  private let family = NSPopUpButton()
  private let size = NSPopUpButton()
  private let fit = NSPopUpButton()
  private let sidebar = NSButton(checkboxWithTitle: "Show contents sidebar in new tabs", target: nil, action: nil)
  private let reopen = NSButton(checkboxWithTitle: "Reopen PDFs from the last session", target: nil, action: nil)
  private let links = NSButton(checkboxWithTitle: "Ask before opening external links", target: nil, action: nil)
  private let updates = NSButton(checkboxWithTitle: "Check for updates on open and hourly", target: nil, action: nil)
  private let preview = NSTextField(labelWithString: "The quick brown fox jumps over the lazy dog.")

  init() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
      styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.title = "Settings"
    window.tabbingMode = .disallowed
    window.isReleasedWhenClosed = false
    window.center()
    super.init(window: window)
    appearance.addItems(withTitles: ["System", "Light", "Dark"])
    for icon in AppSettings.AppIcon.allCases {
      appIcon.addItem(withTitle: icon.title)
      let thumbnail = icon.image
      thumbnail?.size = NSSize(width: 18, height: 18)
      appIcon.lastItem?.image = thumbnail
    }
    appIcon.setAccessibilityLabel("App icon")
    family.addItems(withTitles: ["System"] + NSFontManager.shared.availableFontFamilies.sorted())
    for points in 11...20 { size.addItem(withTitle: "\(points) pt"); size.lastItem?.tag = points }
    fit.addItems(withTitles: ["Fit Width", "Fit Page", "Actual Size"])
    for control in [appearance, appIcon, family, size, fit] {
      control.target = self
      control.action = #selector(update(_:))
    }
    for control in [sidebar, links, updates, reopen] { control.target = self; control.action = #selector(update(_:)) }
    preview.lineBreakMode = .byTruncatingTail
    preview.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let note = NSTextField(wrappingLabelWithString: "Font settings apply to the interface. PDF text uses the document’s fonts.")
    note.font = .systemFont(ofSize: 11)
    note.textColor = .secondaryLabelColor
    let reset = NSButton(title: "Restore Defaults", target: self, action: #selector(restoreDefaults))
    reset.bezelStyle = .rounded
    let grid = NSGridView(views: [
      [NSTextField(labelWithString: "Appearance"), appearance],
      [NSTextField(labelWithString: "App icon"), appIcon],
      [NSTextField(labelWithString: "Font family"), family],
      [NSTextField(labelWithString: "Font size"), size],
      [NSTextField(labelWithString: "Preview"), preview],
      [NSGridCell.emptyContentView, note],
      [NSTextField(labelWithString: "New documents"), fit],
      [NSGridCell.emptyContentView, sidebar],
      [NSGridCell.emptyContentView, links],
      [NSGridCell.emptyContentView, updates],
      [NSGridCell.emptyContentView, reopen],
      [NSGridCell.emptyContentView, reset],
    ])
    grid.rowSpacing = 18
    grid.columnSpacing = 20
    grid.column(at: 0).xPlacement = .trailing
    grid.column(at: 1).xPlacement = .fill
    grid.yPlacement = .center
    grid.translatesAutoresizingMaskIntoConstraints = false
    window.contentView!.addSubview(grid)
    NSLayoutConstraint.activate([
      grid.topAnchor.constraint(equalTo: window.contentView!.topAnchor, constant: 28),
      grid.leadingAnchor.constraint(equalTo: window.contentView!.leadingAnchor, constant: 24),
      grid.trailingAnchor.constraint(equalTo: window.contentView!.trailingAnchor, constant: -24),
      grid.bottomAnchor.constraint(lessThanOrEqualTo: window.contentView!.bottomAnchor, constant: -24),
      family.widthAnchor.constraint(lessThanOrEqualToConstant: 310),
      note.widthAnchor.constraint(lessThanOrEqualToConstant: 310),
    ])
    syncControls()
  }
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
  private func syncControls() {
    appearance.selectItem(at: AppSettings.Appearance.allCases.firstIndex(of: settings.appearance) ?? 0)
    appIcon.selectItem(withTitle: settings.appIcon.title)
    family.selectItem(withTitle: settings.fontFamily)
    if family.indexOfSelectedItem < 0 { family.selectItem(at: 0) }
    size.selectItem(withTag: Int(settings.fontSize))
    fit.selectItem(at: AppSettings.PageFit.allCases.firstIndex(of: settings.defaultFit) ?? 0)
    sidebar.state = settings.showSidebar ? .on : .off
    links.state = settings.confirmLinks ? .on : .off
    reopen.state = settings.reopenPDFs ? .on : .off
    updates.state = settings.checkUpdates ? .on : .off
    preview.font = settings.font()
  }
  @objc private func update(_ sender: NSControl) {
    if sender === appearance { settings.appearance = AppSettings.Appearance.allCases[appearance.indexOfSelectedItem] }
    if sender === appIcon { settings.appIcon = AppSettings.AppIcon.allCases[appIcon.indexOfSelectedItem] }
    if sender === family { settings.fontFamily = family.titleOfSelectedItem ?? "System" }
    if sender === size { settings.fontSize = CGFloat(size.selectedTag()) }
    if sender === fit { settings.defaultFit = AppSettings.PageFit.allCases[fit.indexOfSelectedItem] }
    if sender === sidebar { settings.showSidebar = sidebar.state == .on }
    if sender === links { settings.confirmLinks = links.state == .on }
    if sender === reopen { settings.reopenPDFs = reopen.state == .on }
    if sender === updates { settings.checkUpdates = updates.state == .on }
    preview.font = settings.font()
  }
  @objc private func restoreDefaults() { settings.reset(); syncControls() }
}
