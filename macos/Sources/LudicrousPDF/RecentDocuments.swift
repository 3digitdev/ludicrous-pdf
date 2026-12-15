import Foundation

final class RecentDocuments {
  private let defaults: UserDefaults
  private let key = "Brick.RecentDocuments"
  private let limit = 10

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  var urls: [URL] {
    Array((defaults.stringArray(forKey: key) ?? []).prefix(limit))
      .map { URL(fileURLWithPath: $0) }
  }

  func record(_ url: URL) {
    guard url.isFileURL else { return }
    let path = url.standardizedFileURL.resolvingSymlinksInPath().path
    var paths = urls.map(\.path).filter { $0 != path }
    paths.insert(path, at: 0)
    defaults.set(Array(paths.prefix(limit)), forKey: key)
  }

  func clear() { defaults.removeObject(forKey: key) }
}
