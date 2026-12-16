import AppKit

final class AppSettings {
  static let shared = AppSettings()
  static let changed = Notification.Name("LudicrousPDF.settingsChanged")
  private let defaults: UserDefaults
  private let prefix = "LudicrousPDF.Settings."
  enum Appearance: String, CaseIterable { case system, light, dark }
  enum AppIcon: String, CaseIterable {
    case printShop, rainbow
    var title: String { self == .rainbow ? "Rainbow" : "Print Shop" }
    var image: NSImage? {
      guard let url = Bundle.main.url(forResource: self == .rainbow ? "Rainbow" : "AppIcon", withExtension: "png") else { return nil }
      return NSImage(byReferencing: url)
    }

    // Custom Dock images bypass the sizing macOS applies to bundled icons.
    // Center the visible artwork in the same 824 pt square on a 1024 pt canvas.
    var dockImage: NSImage? {
      guard let artwork = image else { return nil }
      let visibleWidth: CGFloat = self == .rainbow ? 1020 : 1010
      let scale = 824 / visibleWidth
      return NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { rect in
        let target = rect.insetBy(dx: rect.width * (1 - scale) / 2, dy: rect.height * (1 - scale) / 2)
        artwork.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                     respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
        return true
      }
    }
  }
  enum PageFit: String, CaseIterable { case width, page, actual }

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }
  var appearance: Appearance {
    get { Appearance(rawValue: defaults.string(forKey: prefix + "appearance") ?? "") ?? .system }
    set { save(newValue.rawValue, "appearance") }
  }
  var appIcon: AppIcon {
    get { AppIcon(rawValue: defaults.string(forKey: prefix + "appIcon") ?? "") ?? .printShop }
    set { save(newValue.rawValue, "appIcon") }
  }
  var fontFamily: String {
    get { defaults.string(forKey: prefix + "fontFamily") ?? "System" }
    set { save(newValue, "fontFamily") }
  }
  var fontSize: CGFloat {
    get {
      let value = defaults.object(forKey: prefix + "fontSize") as? Double ?? 13
      return value.isFinite ? min(20, max(11, value)) : 13
    }
    set { save(Double(newValue.isFinite ? min(20, max(11, newValue)) : 13), "fontSize") }
  }
  var defaultFit: PageFit {
    get { PageFit(rawValue: defaults.string(forKey: prefix + "defaultFit") ?? "") ?? .width }
    set { save(newValue.rawValue, "defaultFit") }
  }
  var showSidebar: Bool {
    get { defaults.object(forKey: prefix + "showSidebar") as? Bool ?? true }
    set { save(newValue, "showSidebar") }
  }
  var reopenPDFs: Bool {
    get { defaults.object(forKey: prefix + "reopenPDFs") as? Bool ?? true }
    set {
      if !newValue { defaults.removeObject(forKey: prefix + "session") }
      save(newValue, "reopenPDFs")
    }
  }
  var sessionData: Data? {
    get { reopenPDFs ? defaults.data(forKey: prefix + "session") : nil }
    set { defaults.set(reopenPDFs ? newValue : nil, forKey: prefix + "session") }
  }
  var confirmLinks: Bool {
    get { defaults.object(forKey: prefix + "confirmLinks") as? Bool ?? true }
    set { save(newValue, "confirmLinks") }
  }
  var checkUpdates: Bool {
    get { defaults.object(forKey: prefix + "checkUpdates") as? Bool ?? true }
    set { save(newValue, "checkUpdates") }
  }
  func font(offset: CGFloat = 0, weight: NSFont.Weight = .regular) -> NSFont {
    let size = max(9, fontSize + offset)
    guard fontFamily != "System",
      let font = NSFontManager.shared.font(withFamily: fontFamily, traits: [], weight: 5, size: size)
    else { return .systemFont(ofSize: size, weight: weight) }
    return weight >= .medium ? NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) : font
  }
  func applyAppearance() {
    switch appearance {
    case .system: NSApp.appearance = nil
    case .light: NSApp.appearance = NSAppearance(named: .aqua)
    case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
    }
  }
  func reset() {
    for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
      defaults.removeObject(forKey: key)
    }
    NotificationCenter.default.post(name: Self.changed, object: self)
  }
  private func save(_ value: Any, _ key: String) {
    defaults.set(value, forKey: prefix + key)
    NotificationCenter.default.post(name: Self.changed, object: self)
  }
  static func migrateLegacyPreferences(into defaults: UserDefaults = .standard) {
    let marker = "LudicrousPDF.migratedBrickPreferences"
    guard !defaults.bool(forKey: marker) else { return }
    // Keep the old key names so bookmarks and recent documents survive the rename.
    for (key, value) in defaults.persistentDomain(forName: "dev.brick.pdf") ?? [:]
      where key.hasPrefix("Brick.") && defaults.object(forKey: key) == nil {
      defaults.set(value, forKey: key)
    }
    defaults.set(true, forKey: marker)
  }
}
