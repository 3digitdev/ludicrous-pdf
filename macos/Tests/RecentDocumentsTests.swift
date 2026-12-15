import Foundation

@main
struct RecentDocumentsTests {
  static func main() {
    let suite = "dev.brick.tests.recents.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let recent = RecentDocuments(defaults: defaults)
    precondition(recent.urls.isEmpty)

    let urls = (0..<12).map {
      URL(fileURLWithPath: "/Users/Shared/BrickRecentTests/Document\($0).pdf")
    }
    for url in urls { recent.record(url) }
    precondition(recent.urls.count == 10)
    precondition(recent.urls.map(\.lastPathComponent) == (2..<12).reversed().map { "Document\($0).pdf" })
    print("PASS capped at 10, newest first")

    recent.record(urls[5])
    precondition(recent.urls.first?.lastPathComponent == "Document5.pdf")
    precondition(recent.urls.count == 10)
    precondition(Set(recent.urls).count == 10)
    print("PASS reopening moves the file to the top without duplicates")

    recent.record(URL(fileURLWithPath: "/Users/Shared/BrickRecentTests/unused/../Document5.pdf"))
    precondition(recent.urls.count == 10)
    precondition(recent.urls.filter { $0.lastPathComponent == "Document5.pdf" }.count == 1)
    print("PASS equivalent paths are deduplicated")

    let restored = RecentDocuments(defaults: UserDefaults(suiteName: suite)!)
    precondition(restored.urls == recent.urls)
    print("PASS history is restored from preferences")

    recent.record(URL(string: "https://example.com/document.pdf")!)
    precondition(recent.urls == restored.urls)
    precondition(recent.urls.count == 10 && recent.urls.first?.lastPathComponent == "Document5.pdf")
    print("PASS non-file URLs are ignored")

    recent.clear()
    precondition(recent.urls.isEmpty && restored.urls.isEmpty)
    print("PASS Clear Menu removes stored history")
  }
}
