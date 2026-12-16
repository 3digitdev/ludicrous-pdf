import Foundation
import CoreGraphics

@main
struct TandemTests {
  static func main() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("tandem-tests-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let a = root.appendingPathComponent("a.pdf"), b = root.appendingPathComponent("b.pdf")
    try Data("%PDF-1.7\nfirst document".utf8).write(to: a)
    try Data("%PDF-1.7\nsecond document".utf8).write(to: b)
    let references = try [a, b].map { try TandemDocument.capture($0) }
    var workspace = TandemWorkspace(title: "Tandem test", documents: references)
    workspace.positions[0] = TandemPosition(page: 17, zoom: 1.7, fit: "actual", scrollX: 0.2, scrollY: 0.7, rotation: 1)
    workspace.positions[0].pageMode = "continuousFacing"
    workspace.positions[0].pageOffsetY = 0.4
    workspace.layout = .windows
    let source = PassageAnchor(document: references[0].id, page: 17, start: 40, length: 6,
      quote: "dragon", prefix: "a sleeping ", suffix: " guards", rects: [CGRect(x: 20, y: 30, width: 50, height: 12)])
    let target = PassageAnchor(document: references[1].id, page: 3, start: 90, length: 6, quote: "dragon", rects: [])
    workspace.marks.append(TandemMark(source: source, target: target, note: "Compare these descriptions"))
    let store = TandemStore(root: root.appendingPathComponent("library"))
    try store.save(workspace)
    let loaded = try store.load(store.root.appendingPathComponent(workspace.id.uuidString + ".tandem"))
    precondition(loaded == workspace)
    var reversed = loaded
    precondition(reversed.leftIndex == 0)
    reversed.leftDocumentID = references[1].id
    let saved = try JSONEncoder().encode(reversed)
    reversed = try JSONDecoder().decode(TandemWorkspace.self, from: saved)
    precondition(reversed.leftIndex == 1)
    reversed.makePrimary(1)
    precondition(reversed.leftIndex == 0 && reversed.documents[0].id == references[1].id)
    precondition(reversed.positions[1] == workspace.positions[0] && reversed.marks == workspace.marks)
    reversed.makePrimary(1)
    precondition(reversed.leftIndex == 1 && reversed.positions == workspace.positions)
    print("PASS saved side follows the PDF when either partner opens first")
    precondition(store.matches(a).first?.id == workspace.id && store.matches(b).first?.id == workspace.id)
    print("PASS workspace, reading positions, layout, bidirectional links, and notes round-trip")
    let choices = TandemStore(root: root.appendingPathComponent("choices"))
    let c = root.appendingPathComponent("another.pdf")
    try Data("%PDF-1.7\nthird document".utf8).write(to: c)
    try choices.save(workspace)
    let other = TandemWorkspace(title: "Other", documents: [try TandemDocument.capture(c), references[0]])
    try choices.save(other)
    let matches = choices.matches(a)
    precondition(matches.map(\.id) == [other.id, workspace.id])
    precondition(matches.map(\.currentOnLeft) == [false, true])
    precondition(matches.map(\.partner) == [c.standardizedFileURL, b.standardizedFileURL])
    precondition(choices.matches(b).count == 1 && choices.matches(root).isEmpty)
    let chosen = try choices.workspace(for: matches[1], opening: a, onLeft: false)
    precondition(chosen.id == workspace.id && chosen.leftIndex == 1 && chosen.marks == workspace.marks)
    let catalog = choices.root.appendingPathComponent("catalog.json")
    var legacy = try JSONSerialization.jsonObject(with: Data(contentsOf: catalog)) as! [[String: Any]]
    for i in legacy.indices { legacy[i].removeValue(forKey: "leftIndex") }
    try JSONSerialization.data(withJSONObject: legacy).write(to: catalog)
    precondition(choices.matches(a).map(\.currentOnLeft) == [false, true])
    print("PASS companion choices, saved sides, selected workspace links and older catalogs")
    let moved = root.appendingPathComponent("renamed-a.pdf")
    try fm.moveItem(at: a, to: moved)
    precondition(references[0].resolve()?.standardizedFileURL == moved.standardizedFileURL)
    precondition(store.matches(moved).first?.id == workspace.id)
    try fm.removeItem(at: moved)
    precondition(references[0].resolve() == nil)
    print("PASS file bookmarks and catalog locate renamed PDFs and report missing files")
    var invalid = workspace
    invalid.positions[0].zoom = .infinity
    precondition((try? invalid.validate()) == nil)
    invalid = workspace; invalid.documents.removeLast()
    precondition((try? invalid.validate()) == nil)
    invalid = workspace; invalid.marks[0].source.document = UUID()
    precondition((try? invalid.validate()) == nil)
    invalid = workspace; invalid.version = 99
    precondition((try? invalid.validate()) == nil)
    invalid = workspace; invalid.positions[0].pageMode = "invalid"
    precondition((try? invalid.validate()) == nil)
    var escape = references[0]; escape.path = "../b.pdf"; escape.bookmark = nil
    precondition(escape.resolve(relativeTo: root) == nil)
    print("PASS unsupported versions, invalid references, unbounded geometry, and path traversal are rejected")
    let stage = root.appendingPathComponent("export-stage", isDirectory: true)
    try fm.createDirectory(at: stage.appendingPathComponent("Documents"), withIntermediateDirectories: true)
    var portable = workspace
    for i in 0..<2 {
      portable.documents[i].path = "Documents/\(references[i].id.uuidString).pdf"
      portable.documents[i].bookmark = nil; portable.documents[i].fileID = nil
      try Data("%PDF-1.7\nportable \(i)".utf8).write(to: stage.appendingPathComponent(portable.documents[i].path))
    }
    try JSONEncoder().encode(portable).write(to: stage.appendingPathComponent("manifest.tandem"))
    let destination = root.appendingPathComponent("Shared.tandempdf", isDirectory: true)
    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
    try Data("previous export".utf8).write(to: destination.appendingPathComponent("old.txt"))
    try TandemStore.finishPackage(stage: stage, destination: destination)
    precondition(!fm.fileExists(atPath: stage.path) && !fm.fileExists(atPath: destination.appendingPathComponent("old.txt").path))
    let importedStore = TandemStore(root: root.appendingPathComponent("imported-library"))
    let imported = try importedStore.importWorkspace(destination)
    precondition(imported.marks == workspace.marks && imported.documents.allSatisfy { $0.resolve() != nil })
    precondition(importedStore.matches(imported.documents[0].resolve()!).first?.id == workspace.id)
    var newer = imported; newer.marks[0].note = "A newer local edit"; newer.modified = Date().addingTimeInterval(10)
    try importedStore.save(newer)
    let reopened = try importedStore.importWorkspace(destination)
    precondition(reopened.marks[0].note == "A newer local edit")
    print("PASS portable package import, atomic replacement, and protection of newer local edits")
  }
}
