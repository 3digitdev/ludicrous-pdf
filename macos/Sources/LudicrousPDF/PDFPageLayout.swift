import Foundation
import CoreGraphics

enum PDFPageMode: String, CaseIterable, Codable {
  case single, facing, continuous, continuousFacing
  var isContinuous: Bool { self == .continuous || self == .continuousFacing }
  var isFacing: Bool { self == .facing || self == .continuousFacing }
  func adjacentPage(to page: Int, forward: Bool) -> Int {
    isFacing ? max(0, (page / 2 + (forward ? 1 : -1)) * 2) : page + (forward ? 1 : -1)
  }
}

/// Geometry only. Unknown pages use an estimate until they enter the viewport;
/// no PDF parsing or page views are created for the rest of the document.
struct PDFPageLayout {
  static func normalized(_ rect: CGRect, size: CGSize, rotation: Int) -> CGRect {
    let width = rotation % 2 == 0 ? size.width : size.height
    let height = rotation % 2 == 0 ? size.height : size.width
    let r = CGRect(x: rect.minX / width, y: 1 - rect.maxY / height, width: rect.width / width, height: rect.height / height)
    switch rotation {
    case 1: return CGRect(x: 1 - r.maxY, y: r.minX, width: r.height, height: r.width)
    case 2: return CGRect(x: 1 - r.maxX, y: 1 - r.maxY, width: r.width, height: r.height)
    case 3: return CGRect(x: r.minY, y: 1 - r.maxX, width: r.height, height: r.width)
    default: return r
    }
  }
  var count = 0
  var mode: PDFPageMode = .single
  var sizes: [Int: CGSize] = [:]
  var estimate = CGSize(width: 612, height: 792)
  private(set) var frames: [CGRect] = []
  private(set) var contentSize = CGSize.zero
  private var rows: [(first: Int, end: CGFloat)] = []
  func size(_ page: Int) -> CGSize { sizes[page] ?? estimate }
  func spreadSize(_ page: Int) -> CGSize {
    guard mode.isFacing else { return size(page) }
    let first = page / 2 * 2, a = size(first)
    guard first + 1 < count else { return a }
    let b = size(first + 1)
    return CGSize(width: a.width + b.width, height: max(a.height, b.height))
  }
  mutating func arrange(page: Int, zoom: CGFloat, viewport: CGSize) {
    guard count > 0 else { frames = []; rows = []; contentSize = viewport; return }
    let columns = mode.isFacing ? 2 : 1
    let first = mode.isContinuous ? 0 : page / columns * columns
    let last = mode.isContinuous ? count : min(count, first + columns)
    var width = viewport.width
    for start in stride(from: first, to: last, by: columns) {
      let span = spreadSize(start)
      let required = span.width * zoom + 48 + (columns == 2 && start + 1 < count ? 16 : 0)
      if required > width + 0.5 { width = ceil(required) }
    }
    frames = Array(repeating: .null, count: count); rows = []
    var y: CGFloat = 24
    for start in stride(from: first, to: last, by: columns) {
      let span = spreadSize(start)
      let gap: CGFloat = columns == 2 && start + 1 < count ? 16 : 0
      var x = (width - span.width * zoom - gap) / 2
      let rowHeight = span.height * zoom
      for index in start..<min(last, start + columns) {
        let size = size(index)
        frames[index] = CGRect(x: x, y: y, width: size.width * zoom, height: size.height * zoom)
        x += size.width * zoom + gap
      }
      rows.append((start, y + rowHeight)); y += rowHeight + 20
    }
    let height = max(viewport.height, y + 4)
    if !mode.isContinuous && y + 4 < viewport.height {
      let offset = (viewport.height - y - 4) / 2
      for i in first..<last { frames[i].origin.y += offset }
      rows = rows.map { ($0.first, $0.end + offset) }
    }
    contentSize = CGSize(width: width, height: height)
  }
  func visiblePages(in rect: CGRect, limit: Int = 12) -> [Int] {
    var low = 0, high = rows.count
    while low < high {
      let middle = (low + high) / 2
      if rows[middle].end < rect.minY { low = middle + 1 } else { high = middle }
    }
    var result: [Int] = []
    for row in rows.dropFirst(low) {
      if frames[row.first].minY > rect.maxY { break }
      for page in row.first..<min(count, row.first + (mode.isFacing ? 2 : 1)) {
        if frames[page].intersects(rect) { result.append(page) }
        if result.count >= limit { return result }
      }
    }
    return result
  }
}
