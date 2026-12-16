import Foundation
import CoreGraphics
import CryptoKit
import Darwin

enum TandemLayout: String, Codable, CaseIterable { case split, windows
  init(from decoder: Decoder) throws {
    let value = try decoder.singleValueContainer().decode(String.self)
    self = value == "quickSwitch" ? .split : Self(rawValue: value) ?? .split
  }
}

struct TandemDocument: Codable, Equatable, Identifiable {
  var id = UUID()
  var path: String
  var bookmark: Data?
  var fileID: String?
  var fingerprint: String
  var name: String { URL(fileURLWithPath: path).lastPathComponent }

  // Called on the workspace I/O queue. Sample 128 KiB rather than hashing a whole book.
  static func capture(_ url: URL) throws -> TandemDocument {
    let values = try url.resourceValues(forKeys: [.fileResourceIdentifierKey, .fileSizeKey, .isRegularFileKey])
    guard values.isRegularFile == true else { throw TandemError.message("Choose a PDF file.") }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var sample = try handle.read(upToCount: 65536) ?? Data()
    let size = values.fileSize ?? 0
    if size > 65536 {
      try handle.seek(toOffset: UInt64(max(65536, size - 65536)))
      sample.append(try handle.read(upToCount: 65536) ?? Data())
    }
    sample.append(Data(String(size).utf8))
    return TandemDocument(path: url.standardizedFileURL.path,
      bookmark: try? url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil),
      fileID: values.fileResourceIdentifier.map { String(describing: $0) },
      fingerprint: SHA256.hash(data: sample).map { String(format: "%02x", $0) }.joined())
  }
  func resolve(relativeTo base: URL? = nil) -> URL? {
    if !path.hasPrefix("/"), let base {
      let url = base.appendingPathComponent(path).standardizedFileURL
      guard url.path.hasPrefix(base.standardizedFileURL.path + "/") else { return nil }
      return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
    if let bookmark {
      var stale = false
      if let url = try? URL(resolvingBookmarkData: bookmark,
          options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
        FileManager.default.fileExists(atPath: url.path) { return url }
    }
    let url = URL(fileURLWithPath: path)
    return FileManager.default.fileExists(atPath: url.path) ? url : nil
  }
}
struct TandemPosition: Codable, Equatable {
  var page = 0
  var zoom: Double = 1
  var fit = "width"
  var scrollX: Double = 0
  var scrollY: Double = 0
  var rotation = 0
  var pageMode: String?
  var pageOffsetX: Double?
  var pageOffsetY: Double?
}
struct PassageAnchor: Codable, Equatable {
  var document: UUID
  var page: Int
  var start: Int
  var length: Int
  var quote: String
  var prefix = ""
  var suffix = ""
  var rects: [CGRect]
}
struct TandemMark: Codable, Equatable, Identifiable {
  var id = UUID()
  var source: PassageAnchor
  var target: PassageAnchor?
  var note = ""
  var pdfAnnotation = false
  var created = Date()
}
struct TandemWorkspace: Codable, Equatable, Identifiable {
  var version = 1
  var id = UUID()
  var title: String
  var documents: [TandemDocument]
  var positions: [TandemPosition] = [.init(), .init()]
  var layout: TandemLayout = .split
  // Reader 0 hosts the window even when the PDF it owns is on the right.
  var leftDocumentID: UUID?
  var leftIndex: Int { documents.firstIndex { $0.id == leftDocumentID } ?? 0 }
  mutating func makePrimary(_ index: Int) {
    guard index == 1 else { return }
    leftDocumentID = documents[leftIndex].id
    documents.swapAt(0, 1)
    positions.swapAt(0, 1)
  }
  var marks: [TandemMark] = []
  var modified = Date()
  var estimatedBytes: Int {
    var total = 2048
    for document in documents { total += (document.bookmark?.count ?? 0) * 2 + document.path.utf8.count * 2 }
    for mark in marks {
      total += 256 + mark.note.utf8.count * 2
      for anchor in [mark.source, mark.target].compactMap({ $0 }) {
        total += (anchor.quote.utf8.count + anchor.prefix.utf8.count + anchor.suffix.utf8.count) * 2
        total += anchor.rects.count * 100
      }
    }
    return total
  }
  func index(of url: URL) -> Int? { documents.firstIndex { $0.path == url.standardizedFileURL.path } }
  func validate() throws {
    guard version == 1, documents.count == 2, positions.count == 2,
      documents[0].id != documents[1].id, title.count <= 500, marks.count <= 10000, estimatedBytes <= 6_000_000,
      documents.allSatisfy({ !$0.path.isEmpty && $0.path.count < 4096 && ($0.bookmark?.count ?? 0) < 1048576 }),
      positions.allSatisfy({ $0.page >= 0 && $0.zoom.isFinite && (0.1...5).contains($0.zoom)
        && $0.scrollX.isFinite && $0.scrollY.isFinite && (0...3).contains($0.rotation)
        && ($0.pageOffsetX?.isFinite ?? true) && ($0.pageOffsetY?.isFinite ?? true)
        && ($0.pageMode == nil || ["single", "facing", "continuous", "continuousFacing"].contains($0.pageMode!)) })
    else { throw TandemError.message("This Tandem workspace is invalid or uses an unsupported format.") }
    let ids = Set(documents.map(\.id))
    for mark in marks {
      guard mark.note.count <= 16000 else { throw TandemError.message("A note is too long.") }
      for anchor in [mark.source, mark.target].compactMap({ $0 }) {
        guard ids.contains(anchor.document), anchor.page >= 0, anchor.start >= 0,
          (0...32768).contains(anchor.length), anchor.quote.count <= 2000,
          anchor.prefix.count <= 200, anchor.suffix.count <= 200, anchor.rects.count <= 512,
          anchor.rects.allSatisfy({ [$0.minX, $0.minY, $0.width, $0.height].allSatisfy { $0.isFinite && abs($0) < 1e8 }
            && $0.width >= 0 && $0.height >= 0 })
        else { throw TandemError.message("This workspace contains an invalid passage link.") }
      }
    }
  }
}
enum TandemError: LocalizedError {
  case message(String)
  var errorDescription: String? { if case .message(let text) = self { return text }; return nil }
}

/// Disk/bookmark work belongs here, never in an AppKit event handler.
final class TandemStore {
  static let shared: TandemStore = {
    let args = CommandLine.arguments
    if args.contains("--snapshot"), let i = args.firstIndex(of: "--tandem-library"), i + 1 < args.count {
      return TandemStore(root: URL(fileURLWithPath: args[i + 1]))
    }
    return TandemStore()
  }()
  static let io = DispatchQueue(label: "LudicrousPDF.tandem.files", qos: .utility, autoreleaseFrequency: .workItem)
  let root: URL
  init(root: URL? = nil) {
    self.root = root ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Ludicrous PDF/Tandems", isDirectory: true)
  }
  private struct Entry: Codable {
    var id: UUID
    var paths: [String]
    var fileIDs: [String?]
    var leftIndex: Int?
  }
  struct Match {
    let id: UUID
    let partner: URL
    let currentOnLeft: Bool
  }
  private func entries() -> [Entry] {
    guard let data = try? Data(contentsOf: root.appendingPathComponent("catalog.json")), data.count < 8_000_000 else { return [] }
    return (try? JSONDecoder().decode([Entry].self, from: data)) ?? []
  }
  func save(_ workspace: TandemWorkspace) throws {
    try workspace.validate()
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let data = try JSONEncoder().encode(workspace)
    guard data.count < 8_000_000 else { throw TandemError.message("This workspace has reached its size limit.") }
    try data.write(to: root.appendingPathComponent(workspace.id.uuidString + ".tandem"), options: .atomic)
    var catalog = entries().filter { $0.id != workspace.id }
    catalog.insert(Entry(id: workspace.id, paths: workspace.documents.map(\.path), fileIDs: workspace.documents.map(\.fileID),
      leftIndex: workspace.leftIndex), at: 0)
    guard catalog.count <= 1000 else { throw TandemError.message("The Tandem library is full. Export an older workspace before creating another.") }
    try JSONEncoder().encode(catalog).write(to: root.appendingPathComponent("catalog.json"), options: .atomic)
  }
  func load(_ url: URL) throws -> TandemWorkspace {
    let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    guard size <= 8_000_000 else { throw TandemError.message("This workspace is too large.") }
    let workspace = try JSONDecoder().decode(TandemWorkspace.self, from: Data(contentsOf: url))
    try workspace.validate()
    return workspace
  }
  func matches(_ url: URL) -> [Match] {
    let path = url.standardizedFileURL.path
    let fileID = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier.map { String(describing: $0) }
    // Keep only menu metadata, even when a PDF belongs to many large workspaces.
    return entries().compactMap { entry in
      guard entry.paths.count == 2, entry.fileIDs.count == 2,
            let current = entry.paths.firstIndex(of: path) ?? fileID.flatMap({ entry.fileIDs.firstIndex(of: $0) })
      else { return nil }
      let file = root.appendingPathComponent(entry.id.uuidString + ".tandem")
      guard FileManager.default.fileExists(atPath: file.path) else { return nil }
      // Older catalogs stored the side only in the workspace.
      guard let left = entry.leftIndex ?? (try? load(file).leftIndex) else { return nil }
      return Match(id: entry.id, partner: URL(fileURLWithPath: entry.paths[1 - current]), currentOnLeft: current == left)
    }
  }
  func workspace(for match: Match, opening url: URL, onLeft: Bool) throws -> TandemWorkspace {
    var workspace = try load(root.appendingPathComponent(match.id.uuidString + ".tandem"))
    for i in workspace.documents.indices {
      if let resolved = workspace.documents[i].resolve() { workspace.documents[i].path = resolved.standardizedFileURL.path }
    }
    guard workspace.id == match.id, let current = workspace.index(of: url) else {
      throw TandemError.message("This PDF no longer belongs to the saved pair.")
    }
    workspace.leftDocumentID = workspace.documents[onLeft ? current : 1 - current].id
    return workspace
  }
  func importWorkspace(_ url: URL) throws -> TandemWorkspace {
    let package = url.pathExtension.lowercased() == "tandempdf"
    let base = package ? url : url.deletingLastPathComponent()
    var workspace = try load(package ? url.appendingPathComponent("manifest.tandem") : url)
    if let local = try? load(root.appendingPathComponent(workspace.id.uuidString + ".tandem")), local.modified > workspace.modified { return local }
    for i in workspace.documents.indices {
      if let resolved = workspace.documents[i].resolve(relativeTo: base) {
        var document = try TandemDocument.capture(resolved)
        document.id = workspace.documents[i].id
        workspace.documents[i] = document
      }
    }
    try save(workspace)
    return workspace
  }
  static func finishPackage(stage: URL, destination: URL) throws {
    if FileManager.default.fileExists(atPath: destination.path) {
      guard renamex_np(stage.path, destination.path, UInt32(RENAME_SWAP)) == 0 else {
        throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
      }
      try? FileManager.default.removeItem(at: stage)
    } else { try FileManager.default.moveItem(at: stage, to: destination) }
  }
}
