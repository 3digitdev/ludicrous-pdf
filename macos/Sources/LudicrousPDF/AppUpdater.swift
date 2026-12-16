import AppKit
import Sparkle

final class AppUpdater: NSObject, SPUUpdaterDelegate {
  private var controller: SPUStandardUpdaterController?
  var hasUnsavedDocuments: (() -> Bool)?

  func start() {
    // Development and test builds never replace the local app with a release.
    guard !CommandLine.arguments.contains("--snapshot"),
      !CommandLine.arguments.contains("--self-test"),
      Bundle.main.object(forInfoDictionaryKey: "LudicrousBuildConfiguration") as? String != "debug",
      Bundle.main.bundleURL.pathExtension == "app" else { return }
    let controller = SPUStandardUpdaterController(
      startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
    self.controller = controller
    configure()
    controller.startUpdater()
    NotificationCenter.default.addObserver(
      self, selector: #selector(configure), name: AppSettings.changed, object: nil)
    if AppSettings.shared.checkUpdates && controller.updater.canCheckForUpdates {
      controller.updater.checkForUpdatesInBackground()
    }
  }
  @objc private func configure() {
    guard let updater = controller?.updater else { return }
    if updater.automaticallyChecksForUpdates != AppSettings.shared.checkUpdates {
      updater.automaticallyChecksForUpdates = AppSettings.shared.checkUpdates
    }
    if updater.updateCheckInterval != 3600 { updater.updateCheckInterval = 3600 }
    if updater.automaticallyDownloadsUpdates { updater.automaticallyDownloadsUpdates = false }
  }
  @objc func checkForUpdates(_ sender: Any? = nil) { controller?.checkForUpdates(sender) }
  func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool {
    guard hasUnsavedDocuments?() == true else { return true }
    let alert = NSAlert()
    alert.messageText = "Save your PDFs before updating"
    alert.informativeText = "Save or close tabs with unsaved changes, then try the update again."
    alert.addButton(withTitle: "OK")
    alert.runModal()
    return false
  }
}
