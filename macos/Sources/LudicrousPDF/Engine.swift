import AppKit
import CBrick

private func deliver(_ work: @escaping () -> Void) {
  RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking], block: work)
}

struct OutlineEntry {
  let title: String
  let parent: Int
  let page: Int
}
struct DocumentInfo {
  let url: URL
  let pages: Int
  let outline: [OutlineEntry]
}
struct PageFrame {
  let index: Int
  let size: CGSize
  let image: CGImage
  let dirty: Bool
  let milliseconds: Double
}

/// PDFium and V8 stay on this dedicated thread, including initialization and teardown.
final class EngineThread: Thread, @unchecked Sendable {
  private let condition = NSCondition()
  private var jobs: [() -> Void] = []
  override init() {
    super.init()
    name = "Brick PDF engine"
    qualityOfService = .userInitiated
  }
  func enqueue(_ job: @escaping () -> Void) {
    condition.lock()
    jobs.append(job)
    condition.signal()
    condition.unlock()
  }
  override func main() {
    while !isCancelled {
      condition.lock()
      while jobs.isEmpty && !isCancelled { condition.wait() }
      let job = jobs.isEmpty ? nil : jobs.removeFirst()
      condition.unlock()
      if let job { autoreleasepool(invoking: job) }
    }
  }
}

struct SearchHit: Equatable {
  let page: Int
  let start: Int
  let length: Int
  var rects: [CGRect]
  let context: String
  let contextMatch: NSRange
}
struct SearchUpdate {
  let hits: [SearchHit]
  let scanned: Int
  let pages: Int
  let complete: Bool
  let limited: Bool
}
private final class SearchScan {
  let token: Int
  let query: [UInt16]
  let matchCase: Bool
  let order: [Int]
  var hits: [SearchHit] = []
  var cursor = 0
  var deliveredFirstHit = false
  init(token: Int, query: String, matchCase: Bool, pages: Int, startPage: Int) {
    self.token = token
    self.query = Array(query.utf16) + [0]
    self.matchCase = matchCase
    order = Array(startPage..<pages) + Array(0..<startPage)
  }
}

final class PDFEngine {
  private static let sharedWorker: EngineThread = {
    let thread = EngineThread()
    thread.start()
    return thread
  }()
  private let worker = PDFEngine.sharedWorker
  private var active = true
  private var pageLoaded = false
  private var searchToken = 0
  private var document: OpaquePointer?
  private var pageIndex = 0
  private var pixelSize = CGSize.zero
  private var renderToken = 0
  private let tokenLock = NSLock()
  private func nextToken() -> Int {
    tokenLock.lock()
    defer { tokenLock.unlock() }
    renderToken += 1
    return renderToken
  }
  private func isCurrent(_ token: Int) -> Bool {
    tokenLock.lock()
    defer { tokenLock.unlock() }
    return token == renderToken
  }
  private var timerPending = false
  private var currentURL: URL?
  var onFrame: ((PageFrame) -> Void)?
  var onNavigate: ((Int) -> Void)?
  var onURI: ((String) -> Void)?
  var onDirty: ((Bool) -> Void)?
  var onError: ((String) -> Void)?

  init() {}
  private var host: BrickHost {
    BrickHost(
      context: Unmanaged.passUnretained(self).toOpaque(),
      navigate: { context, page in
        guard let context else { return }
        let engine = Unmanaged<PDFEngine>.fromOpaque(context).takeUnretainedValue()
        deliver { engine.onNavigate?(Int(page)) }
      },
      uri: { context, value in
        guard let context, let value else { return }
        let engine = Unmanaged<PDFEngine>.fromOpaque(context).takeUnretainedValue()
        let uri = String(cString: value)
        deliver { engine.onURI?(uri) }
      },
      alert: { _, message, title, type in
        let text = message.map(String.init(cString:)) ?? ""
        let heading = title.map(String.init(cString:)) ?? "Document message"
        var result: Int32 = 1
        let signal = DispatchSemaphore(value: 0)
        RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
          defer { signal.signal() }
          let alert = NSAlert()
          alert.messageText = heading
          alert.informativeText = text
          switch type {
          case 1:
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
          case 2:
            alert.addButton(withTitle: "Yes")
            alert.addButton(withTitle: "No")
          case 3:
            alert.addButton(withTitle: "Yes")
            alert.addButton(withTitle: "No")
            alert.addButton(withTitle: "Cancel")
          default: alert.addButton(withTitle: "OK")
          }
          let answer = alert.runModal()
          if type == 2 || type == 3 {
            result =
              answer == .alertFirstButtonReturn ? 4 : answer == .alertSecondButtonReturn ? 3 : 2
          } else {
            result = answer == .alertFirstButtonReturn ? 1 : 2
          }
        }
        signal.wait()
        return result
      })
  }

  func open(
    _ url: URL, password: String? = nil, completion: @escaping (Result<DocumentInfo, Error>) -> Void
  ) {
    _ = nextToken()
    cancelSearch()
    worker.enqueue { [self] in
      let loaded: OpaquePointer? = url.path.withCString { path in
        if let password { return password.withCString { brick_open(path, $0, host) } }
        return brick_open(path, nil, host)
      }
      guard let loaded else {
        let code = brick_last_error()
        let description: String
        switch code {
        case 2: description = "Couldn’t read the file. Check its location and permissions."
        case 3: description = "The file isn’t a valid PDF, or it is damaged."
        case 4: description = "A password is required, or the password is incorrect."
        case 5: description = "This PDF uses unsupported security settings."
        default: description = "Couldn’t open the PDF."
        }
        deliver {
          completion(
            .failure(
              NSError(
                domain: "Brick.PDF", code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: description])))
        }
        return
      }
      if let document { brick_close(document) }
      document = loaded
      pageLoaded = false
      pageIndex = 0
      currentURL = url
      let entries = (0..<brick_outline_count(loaded)).map { i -> OutlineEntry in
        let node = brick_outline(loaded, i)
        return OutlineEntry(
          title: node.title.map(String.init(cString:)) ?? "Untitled", parent: Int(node.parent),
          page: Int(node.page))
      }
      let info = DocumentInfo(url: url, pages: Int(brick_page_count(loaded)), outline: entries)
      deliver { completion(.success(info)) }
    }
  }
  func pageSize(_ index: Int, completion: @escaping (CGSize) -> Void) {
    worker.enqueue { [self] in
      guard let document else { return }
      let size = brick_page_size(document, Int32(index))
      deliver { completion(CGSize(width: size.width, height: size.height)) }
    }
  }
  func render(page index: Int, pixels: CGSize) {
    let token = nextToken()
    worker.enqueue { [self] in
      // Skip obsolete queued renders; never interrupt a PDFium call in flight.
      guard active, isCurrent(token), let document, brick_select_page(document, Int32(index)) != 0
      else {
        return
      }
      pageLoaded = true
      pageIndex = index
      pixelSize = pixels
      paint(document: document, token: token)
    }
  }
  private func paint(document: OpaquePointer, token: Int? = nil) {
    guard active, pageLoaded else { return }
    let start = CFAbsoluteTimeGetCurrent()
    let buffer = brick_render(document, Int32(pixelSize.width), Int32(pixelSize.height))
    guard let ptr = buffer.data, buffer.length > 0 else {
      deliver { [self] in
        onError?("Couldn’t display this page. Try zooming out.")
      }
      return
    }
    // Copy to an immutable provider so the UI owns the pixels after PDFium releases its bitmap.
    let data = Data(bytes: ptr, count: buffer.length)
    let width = Int(buffer.width)
    let height = Int(buffer.height)
    let stride = Int(buffer.stride)
    brick_free_buffer(buffer)
    guard let provider = CGDataProvider(data: data as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(
          rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue
            | CGBitmapInfo.byteOrder32Little.rawValue), provider: provider, decode: nil,
        shouldInterpolate: true, intent: .defaultIntent)
    else { return }
    let size = brick_page_size(document, Int32(pageIndex))
    let frame = PageFrame(
      index: pageIndex, size: CGSize(width: size.width, height: size.height), image: image,
      dirty: brick_dirty(document) != 0, milliseconds: (CFAbsoluteTimeGetCurrent() - start) * 1000)
    deliver { [self] in
      if let token, !isCurrent(token) { return }
      onFrame?(frame)
      onDirty?(frame.dirty)
    }
  }
  func input(
    kind: Int32, point: CGPoint = .zero, key: Int32 = 0, flags: Int32 = 0,
    completion: ((Int) -> Void)? = nil
  ) {
    worker.enqueue { [self] in
      guard let document else { return }
      let location = brick_page_point(document, point.x, point.y)
      let type = brick_field_type(document, location.x, location.y)
      _ = brick_input(document, kind, location.x, location.y, key, flags)
      if kind == 2 && type < 0 {
        let page = brick_link_page(document, location.x, location.y)
        if page >= 0 { deliver { [self] in onNavigate?(Int(page)) } }
        let uri = string(brick_link_uri(document, location.x, location.y))
        if !uri.isEmpty { deliver { [self] in onURI?(uri) } }
      }
      if kind != 0 { paint(document: document) }
      if let completion { deliver { completion(Int(type)) } }
    }
  }
  func insert(_ text: String) {
    let utf16 = Array(text.utf16) + [0]
    worker.enqueue { [self] in
      guard let document else { return }
      utf16.withUnsafeBufferPointer { brick_replace_selection(document, $0.baseAddress) }
      paint(document: document)
    }
  }
  enum Edit { case copy, cut, selectAll, undo, redo }
  func edit(_ action: Edit) {
    worker.enqueue { [self] in
      guard let document else { return }
      switch action {
      case .copy, .cut:
        let text = string(brick_selected_text(document))
        deliver {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
        }
        if action == .cut {
          [UInt16(0)].withUnsafeBufferPointer { brick_replace_selection(document, $0.baseAddress) }
        }
      case .selectAll: _ = brick_select_all(document)
      case .undo: _ = brick_undo(document)
      case .redo: _ = brick_redo(document)
      }
      paint(document: document)
    }
  }
  func tick() {
    guard !timerPending else { return }
    timerPending = true
    worker.enqueue { [self] in
      if active, let document, brick_tick(document) != 0, pageLoaded, pixelSize.width > 0 {
        paint(document: document)
      }
      deliver { [self] in timerPending = false }
    }
  }
  func save(to url: URL, completion: @escaping (Error?) -> Void) {
    worker.enqueue { [self] in
      guard let document else { return }
      let buffer = brick_save(document)
      guard let ptr = buffer.data, buffer.length > 0 else {
        deliver {
          completion(
            NSError(
              domain: "Brick.PDF", code: 1,
              userInfo: [NSLocalizedDescriptionKey: "Couldn’t save the PDF."]))
        }
        return
      }
      let data = Data(bytes: ptr, count: buffer.length)
      brick_free_buffer(buffer)
      do {
        try data.write(to: url, options: .atomic)
        brick_mark_saved(document)
        deliver { [self] in
          onDirty?(false)
          completion(nil)
        }
      } catch { deliver { completion(error) } }
    }
  }
  private func string(_ buffer: BrickBuffer) -> String {
    defer { brick_free_buffer(buffer) }
    guard let ptr = buffer.data else { return "" }
    return String(decoding: UnsafeBufferPointer(start: ptr, count: buffer.length), as: UTF8.self)
  }
  func setActive(_ value: Bool) {
    if !value {
      _ = nextToken()
      cancelSearch()
    }
    worker.enqueue { [self] in
      active = value
      if !value, let document {
        brick_suspend(document)
        pageLoaded = false
        let dirty = brick_dirty(document) != 0
        deliver { [self] in onDirty?(dirty) }
      }
    }
  }
  func rotate(to turns: Int) {
    _ = nextToken()
    worker.enqueue { [self] in if let document { brick_set_rotation(document, Int32(turns)) } }
  }
  func mapRects(_ rects: [CGRect], page: Int, completion: @escaping ([CGRect]) -> Void) {
    worker.enqueue { [self] in
      guard let document, pageLoaded, page == pageIndex else { return }
      let mapped = rects.map { rect -> CGRect in
        let r = brick_view_rect(
          document, BrickRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height))
        return CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
      }
      deliver { completion(mapped) }
    }
  }
  var onSearch: ((SearchUpdate) -> Void)?
  func cancelSearch() {
    tokenLock.lock()
    searchToken += 1
    tokenLock.unlock()
  }
  private func searchIsCurrent(_ token: Int) -> Bool {
    tokenLock.lock()
    defer { tokenLock.unlock() }
    return searchToken == token
  }
  func search(_ query: String, matchCase: Bool, from page: Int) {
    cancelSearch()
    tokenLock.lock()
    let token = searchToken
    tokenLock.unlock()
    worker.enqueue { [self] in
      guard let document, searchIsCurrent(token), !query.isEmpty else { return }
      let pages = Int(brick_page_count(document))
      guard pages > 0 else { return }
      let scan = SearchScan(
        token: token, query: query, matchCase: matchCase, pages: pages,
        startPage: min(max(page, 0), pages - 1))
      searchStep(scan)
    }
  }
  private func searchStep(_ scan: SearchScan) {
    guard let document, searchIsCurrent(scan.token), scan.cursor < scan.order.count else { return }
    let index = scan.order[scan.cursor]
    let remaining = 5000 - scan.hits.count
    let buffer = scan.query.withUnsafeBufferPointer {
      brick_search_page(
        document, Int32(index), $0.baseAddress, scan.matchCase ? 1 : 0, Int32(remaining))
    }
    if let data = buffer.data {
      let rects = UnsafeRawPointer(data).bindMemory(
        to: BrickSearchRect.self, capacity: buffer.length / MemoryLayout<BrickSearchRect>.stride)
      var pageHits: [SearchHit] = []
      for i in 0..<(buffer.length / MemoryLayout<BrickSearchRect>.stride) {
        let item = rects[i]
        let rect = CGRect(
          x: item.rect.x, y: item.rect.y, width: item.rect.width, height: item.rect.height)
        if pageHits.last?.start == Int(item.start) {
          pageHits[pageHits.count - 1].rects.append(rect)
        } else {
          var context = item.context
          let rawSnippet = withUnsafeBytes(of: &context) { bytes in
            String(decoding: bytes.bindMemory(to: UInt16.self).prefix(Int(item.context_length)), as: UTF16.self)
          } as NSString
          let range = NSRange(location: Int(item.match_offset), length: Int(item.match_length))
          func normalized(_ text: String) -> String {
            text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
          }
          let prefix = String(normalized(rawSnippet.substring(to: range.location))
            .drop(while: { $0.isWhitespace || $0 == "\0" }))
          let match = normalized(rawSnippet.substring(with: range))
          let after = normalized(rawSnippet.substring(from: NSMaxRange(range)))
          let snippet = prefix + match + after
          pageHits.append(
            SearchHit(page: index, start: Int(item.start), length: Int(item.length), rects: [rect],
              context: snippet, contextMatch: NSRange(location: prefix.utf16.count, length: match.utf16.count)))
        }
      }
      scan.hits.append(contentsOf: pageHits)
    }
    brick_free_buffer(buffer)
    scan.cursor += 1
    let complete = scan.cursor == scan.order.count || scan.hits.count >= 5000
    if complete || scan.cursor % 8 == 0 || (!scan.deliveredFirstHit && !scan.hits.isEmpty) {
      scan.deliveredFirstHit = !scan.hits.isEmpty
      let update = SearchUpdate(
        hits: scan.hits, scanned: scan.cursor, pages: scan.order.count, complete: complete,
        limited: scan.hits.count >= 5000)
      deliver { [self] in if searchIsCurrent(scan.token) { onSearch?(update) } }
    }
    if !complete { worker.enqueue { [self] in searchStep(scan) } }
  }
  func checkDirty(_ completion: @escaping (Bool) -> Void) {
    worker.enqueue { [self] in
      if let document { brick_commit(document) }
      let dirty = document.map { brick_dirty($0) != 0 } ?? false
      deliver { completion(dirty) }
    }
  }
  func shutdown(completion: @escaping () -> Void) {
    _ = nextToken()
    cancelSearch()
    worker.enqueue { [self] in
      if let document {
        brick_close(document)
        self.document = nil
      }
      RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking], block: completion)
    }
  }
}
