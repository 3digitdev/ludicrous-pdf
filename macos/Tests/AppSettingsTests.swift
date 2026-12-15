import AppKit

@main
struct AppSettingsTests {
  static func main() {
    let suite = "dev.ludicrouspdf.tests.settings.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = AppSettings(defaults: defaults)
    precondition(settings.appearance == .system && settings.fontSize == 13 && settings.fontFamily == "System")
    precondition(settings.defaultFit == .width && settings.showSidebar && settings.confirmLinks && settings.checkUpdates)
    settings.appearance = .dark
    settings.fontFamily = "Helvetica"
    settings.fontSize = 17
    settings.defaultFit = .page
    settings.showSidebar = false
    settings.confirmLinks = false
    settings.checkUpdates = false
    let restored = AppSettings(defaults: UserDefaults(suiteName: suite)!)
    precondition(restored.appearance == .dark && restored.fontFamily == "Helvetica" && restored.fontSize == 17)
    precondition(restored.defaultFit == .page && !restored.showSidebar && !restored.confirmLinks && !restored.checkUpdates)
    precondition(restored.font().pointSize == 17)
    print("PASS settings persist across instances, including appearance, fonts, and reading defaults")
    settings.fontSize = 999
    precondition(settings.fontSize == 20)
    settings.fontSize = -.infinity
    precondition(settings.fontSize == 13)
    defaults.set("unknown", forKey: "LudicrousPDF.Settings.appearance")
    precondition(settings.appearance == .system)
    settings.fontFamily = "FontThatDoesNotExist"
    precondition(settings.font().pointSize == 13)
    print("PASS invalid preferences use safe bounded defaults and missing fonts fall back")
    defaults.set(["/tmp/character.pdf"], forKey: "Brick.RecentDocuments")
    defaults.set(Data([1, 2, 3]), forKey: "Brick.Bookmarks./tmp/character.pdf")
    settings.reset()
    precondition(settings.appearance == .system && settings.fontFamily == "System" && settings.fontSize == 13)
    precondition(settings.showSidebar && settings.confirmLinks && settings.defaultFit == .width && settings.checkUpdates)
    precondition(defaults.stringArray(forKey: "Brick.RecentDocuments") == ["/tmp/character.pdf"])
    precondition(defaults.data(forKey: "Brick.Bookmarks./tmp/character.pdf") == Data([1, 2, 3]))
    print("PASS Restore Defaults preserves bookmarks and recent documents")
  }
}
