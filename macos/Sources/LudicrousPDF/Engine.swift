import AppKit
import CBrick
import Darwin

private func deliver(_ work: @escaping () -> Void) {
  RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking]) {
    autoreleasepool(invoking: work)
  }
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
  var revision: UInt64 = 0
  var annotations: [PDFAnnotation] = []
}
struct PDFAnnotation: Equatable {
  let page: Int
  let index: Int
  let identifier: String
  let editable: Bool
  let hasNote: Bool
  var rects: [CGRect]
}
struct PDFEditingState: Equatable {
  var flags = 0
  var focus = CGRect.zero
  var loaded = false
  var undoTitle = "Undo"
  var redoTitle = "Redo"
  var canUndo = false
  var canRedo = false
  var focusedText: Bool { flags & 1 != 0 }
  var editable: Bool { flags & 2 != 0 }
  var copyable: Bool { flags & 4 != 0 }
  var formSelection: Bool { flags & 32 != 0 }
  var canCopyDocument: Bool { flags & 64 != 0 }
  var canAnnotate: Bool { flags & 128 != 0 }
}
private struct HighlightEdit {
  let passage: TextPassage
  var note: String
  let id: UUID
  var operation: HighlightOperation = .creation
  var removesOnRedo: Bool { if case .deletion = operation { return true }; return false }
  var actionName: String {
    switch operation {
    case .creation: return note.isEmpty ? "Highlight" : "Note"
    case .deletion: return "Delete Highlight"
    case .note: return "Edit Note"
    }
  }
}
private enum HighlightOperation { case creation, deletion, note(String) }

/// PDFium and V8 stay on this dedicated thread, including initialization and teardown.
final class EngineThread: Thread, @unchecked Sendable {
  private let condition = NSCondition()
  private var jobs: [(key: String?, work: () -> Void)] = []
  override init() {
    super.init()
    name = "Brick PDF engine"
    qualityOfService = .userInitiated
  }
  func enqueue(_ job: @escaping () -> Void) {
    condition.lock()
    jobs.append((nil, job))
    condition.signal()
    condition.unlock()
  }
  func enqueueLatest(key: String, _ job: @escaping () -> Void) {
    condition.lock()
    if let index = jobs.lastIndex(where: { $0.key == key }) { jobs[index] = (key, job) }
    else { jobs.append((key, job)) }
    condition.signal(); condition.unlock()
  }
  override func main() {
    while !isCancelled {
      condition.lock()
      while jobs.isEmpty && !isCancelled { condition.wait() }
      let job = jobs.isEmpty ? nil : jobs.removeFirst().work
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
struct TextPassage {
  let page: Int
  let start: Int
  let length: Int
  let text: String
  let rects: [CGRect]
  let viewRects: [CGRect]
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
  var lastDelivery = 0.0
  init(token: Int, query: String, matchCase: Bool, pages: Int, startPage: Int) {
    self.token = token
    self.query = Array(query.utf16) + [0]
    self.matchCase = matchCase
    order = Array(startPage..<pages) + Array(0..<startPage)
  }
}
private final class AnchorScan {
  let anchor: PassageAnchor
  let token: Int
  let order: [Int]
  let query: [UInt16]
  var cursor = 0
  var candidates: [PassageAnchor] = []
  var fallback: [PassageAnchor] = []
  init(anchor: PassageAnchor, token: Int, pages: Int) {
    self.anchor = anchor; self.token = token
    order = [anchor.page].filter { $0 < pages } + (0..<pages).filter { $0 != anchor.page }
    query = Array(String(anchor.quote.prefix(160)).utf16) + [0]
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
  private var hasMutations = false
  private var searchToken = 0
  private var document: OpaquePointer?
  private var pageIndex = 0
  private var pixelSize = CGSize.zero
  private var renderToken = 0
  private let tokenLock = NSLock()
  private let frameLock = NSLock()
  private var pendingFrame: (PageFrame, Int?)?
  private var frameDeliveryScheduled = false
  private var previewToken = 0
  func cancelPreviews() { tokenLock.lock(); previewToken += 1; tokenLock.unlock() }
  private func previewCurrent(_ value: Int) -> Bool {
    tokenLock.lock(); defer { tokenLock.unlock() }; return value == previewToken
  }
  func previewPages(_ pages: [Int], scale: CGFloat, pixelBudget: CGFloat, completion: @escaping (PageFrame) -> Void) {
    tokenLock.lock(); previewToken += 1; let token = previewToken; tokenLock.unlock()
    previewStep(Array(pages.prefix(12)), scale: scale, pixelBudget: pixelBudget, token: token, completion: completion)
  }
  private func previewStep(_ pages: [Int], scale: CGFloat, pixelBudget: CGFloat, token: Int,
    completion: @escaping (PageFrame) -> Void) {
    guard let page = pages.first else { return }
    worker.enqueueLatest(key: "preview-\(ObjectIdentifier(self))") { [self] in
      guard active, previewCurrent(token), let document else { return }
      let size = brick_page_size(document, Int32(page))
      guard size.width > 0, size.height > 0 else { return }
      let factor = min(scale, sqrt(pixelBudget / (size.width * size.height)), 15_000 / max(size.width, size.height))
      let buffer = brick_render_preview(document, Int32(page), Int32(max(1, floor(size.width * factor))), Int32(max(1, floor(size.height * factor))))
      defer { brick_free_buffer(buffer) }
      guard previewCurrent(token), let ptr = buffer.data else { return }
      let data = Data(bytes: ptr, count: buffer.length)
      if let provider = CGDataProvider(data: data as CFData), let image = CGImage(width: Int(buffer.width), height: Int(buffer.height),
        bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(buffer.stride), space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
        provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) {
        let frame = PageFrame(index: page, size: CGSize(width: size.width, height: size.height), image: image, dirty: false, milliseconds: 0)
        deliver { [weak self] in if self?.previewCurrent(token) == true { completion(frame) } }
      }
      previewStep(Array(pages.dropFirst()), scale: scale, pixelBudget: pixelBudget, token: token, completion: completion)
    }
  }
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
  private var timerWork: DispatchWorkItem?
  private var timerDeadline: TimeInterval?
  private var timersPaused = false
  private var highlightUndo: [HighlightEdit] = []
  private var highlightRedo: [HighlightEdit] = []
  private var annotationCache: [PDFAnnotation] = []
  private var annotationCachePage = -1
  private var annotationCacheRevision: UInt64 = .max
  var onEditingState: ((PDFEditingState) -> Void)?
  private var lastEditingState: PDFEditingState?
  var onAnnotationChange: ((Int) -> Void)?
  private func publishEditingState() {
    let raw = document.map { brick_edit_state($0) } ?? BrickEditState()
    var state = PDFEditingState(flags: Int(raw.flags), focus: CGRect(x: raw.focus.x, y: raw.focus.y, width: raw.focus.width, height: raw.focus.height), loaded: pageLoaded)
    state.canUndo = raw.flags & 8 != 0 || !highlightUndo.isEmpty
    state.canRedo = raw.flags & 16 != 0 || !highlightRedo.isEmpty
    if raw.flags & 8 == 0, let last = highlightUndo.last { state.undoTitle = "Undo \(last.actionName)" }
    if raw.flags & 16 == 0, let last = highlightRedo.last { state.redoTitle = "Redo \(last.actionName)" }
    guard lastEditingState != state else { return }
    lastEditingState = state
    deliver { [weak self] in self?.onEditingState?(state) }
  }
  private func annotations(_ document: OpaquePointer, fresh: Bool = false) -> [PDFAnnotation] {
    let revision = brick_content_revision(document)
    if !fresh, annotationCachePage == pageIndex, annotationCacheRevision == revision { return annotationCache }
    let buffer = brick_annotation_regions(document)
    defer { brick_free_buffer(buffer) }
    var result: [PDFAnnotation] = []
    if let data = buffer.data {
      let count = buffer.length / MemoryLayout<BrickAnnotationRegion>.stride
      let records = UnsafeRawPointer(data).bindMemory(to: BrickAnnotationRegion.self, capacity: count)
      for i in 0..<count {
        var record = records[i]
        let name = withUnsafeBytes(of: &record.identifier) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let r = record.rect, rect = CGRect(x: r.x, y: r.y, width: r.width, height: r.height)
        if result.last?.index == Int(record.index) { result[result.count - 1].rects.append(rect) }
        else { result.append(PDFAnnotation(page: pageIndex, index: Int(record.index), identifier: name, editable: record.editable != 0, hasNote: record.has_note != 0, rects: [rect])) }
      }
    }
    annotationCachePage = pageIndex; annotationCacheRevision = revision; annotationCache = result
    return result
  }
  private func recordHighlightEdit(_ change: HighlightEdit) {
    highlightUndo.append(change); highlightRedo = []
    while highlightUndo.count > 32 || highlightUndo.reduce(0, { count, item in
      let previous: Int
      if case .note(let text) = item.operation { previous = text.utf8.count } else { previous = 0 }
      return count + item.passage.text.utf8.count + item.note.utf8.count + previous + item.passage.rects.count * 64
    }) > 4_000_000 { highlightUndo.removeFirst() }
  }
  private var textStart: Int?
  private var textLength = 0
  private var textDragging = false
  private var wordSelection = false
  private var pointerBatch = UUID()
  private var anchorToken = 0
  var onSelection: ((TextPassage?) -> Void)?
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
    cancelLocation()
    cancelSearch()
    cancelPreviews()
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
      lastEditingState = nil
      highlightUndo = []; highlightRedo = []; annotationCache = []; annotationCachePage = -1
      hasMutations = false
      textStart = nil
      textLength = 0
      selectedRange = nil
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
      scheduleTimer()
      deliver { completion(.success(info)) }
    }
  }
  func pageSize(_ index: Int, completion: @escaping (CGSize) -> Void) {
    worker.enqueueLatest(key: "page-size-\(ObjectIdentifier(self))") { [self] in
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
      if pageIndex != index { textStart = nil; textLength = 0; textDragging = false; selectedRange = nil }
      pageIndex = index
      pixelSize = pixels
      paint(document: document, token: token)
      if let (start, length) = selectedRange { emitSelection(document, start: start, length: length) }
    }
  }
  private func paint(document: OpaquePointer, token: Int? = nil) {
    defer { scheduleTimer(); publishEditingState() }
    guard active, pageLoaded else { return }
    let start = CFAbsoluteTimeGetCurrent()
    let buffer = brick_render(document, Int32(pixelSize.width), Int32(pixelSize.height))
    guard let ptr = buffer.data, buffer.length > 0 else {
      deliver { [self] in
        onError?("Couldn’t display this page. Try zooming out.")
      }
      return
    }
    if let token, !isCurrent(token) { brick_free_buffer(buffer); return }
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
      dirty: brick_dirty(document) != 0, milliseconds: (CFAbsoluteTimeGetCurrent() - start) * 1000,
      revision: brick_content_revision(document), annotations: annotations(document))
    if frame.dirty { hasMutations = true }
    frameLock.lock()
    pendingFrame = (frame, token)
    let schedule = !frameDeliveryScheduled
    frameDeliveryScheduled = true
    frameLock.unlock()
    if schedule {
      deliver { [self] in
        frameLock.lock(); let pending = pendingFrame; pendingFrame = nil; frameDeliveryScheduled = false; frameLock.unlock()
        guard let (frame, token) = pending else { return }
        if let token, !isCurrent(token) { return }
        onFrame?(frame); onDirty?(frame.dirty)
      }
    }
  }
  func input(
    kind: Int32, point: CGPoint = .zero, key: Int32 = 0, flags: Int32 = 0,
    page requestedPage: Int? = nil,
    completion: (() -> Void)? = nil
  ) {
    tokenLock.lock()
    if kind != 0 { pointerBatch = UUID() }
    let batch = "\(ObjectIdentifier(self))-\(pointerBatch)"
    tokenLock.unlock()
    let work = { [self] in
      defer {
        if kind != 0 || flags & 64 != 0 { publishEditingState() }
        if let completion { deliver(completion) }
      }
      guard let document else { return }
      if let requestedPage, requestedPage != pageIndex || !pageLoaded {
        guard active, brick_select_page(document, Int32(requestedPage)) != 0 else { return }
        pageIndex = requestedPage; pageLoaded = true
        textStart = nil; textLength = 0; textDragging = false; selectedRange = nil
      }
      let location = brick_page_point(document, point.x, point.y)
      let type = brick_field_type(document, location.x, location.y)
      if kind == 1, flags & 1 != 0, selectedRange != nil, type < 0 {
        let hit = brick_text_hit(document, point.x, point.y)
        if hit >= 0 {
          let origin = textStart ?? selectedRange!.0
          textDragging = true; wordSelection = false; textStart = origin
          emitSelection(document, start: min(origin, Int(hit)), length: min(32768, abs(Int(hit) - origin) + 1))
          return
        }
      }
      if kind == 1 || kind == 6 {
        textDragging = false
        wordSelection = false
        textStart = nil
        textLength = 0
        selectedRange = nil
        deliver { [self] in onSelection?(nil) }
        if type < 0 {
          brick_commit(document)
          let hit = brick_text_hit(document, point.x, point.y)
          if hit >= 0 {
            textStart = Int(hit)
            textDragging = true
            if kind == 6 {
              wordSelection = true
              let word = brick_text_word(document, hit)
              textStart = Int(word.start); textLength = Int(word.length)
              emitSelection(document)
            }
          }
          return
        }
      }
      if textDragging, (kind == 0 && flags & 64 != 0) || kind == 2 {
        if kind == 2 && wordSelection { wordSelection = false; textDragging = false; return }
        let hit = brick_text_hit(document, point.x, point.y)
        if kind == 2, textLength == 0, Int(hit) == textStart {
          textDragging = false
          let page = brick_link_page(document, location.x, location.y)
          if page >= 0 { deliver { [self] in onNavigate?(Int(page)) } }
          let uri = string(brick_link_uri(document, location.x, location.y))
          if !uri.isEmpty { deliver { [self] in onURI?(uri) } }
          return
        }
        if hit >= 0, let first = textStart, Int(hit) != first || textLength == 0 {
          let end = Int(hit)
          emitSelection(document, start: min(first, end), length: min(32768, abs(end - first) + 1))
        }
        if kind == 2 { textDragging = false }
        return
      }
      _ = brick_input(document, kind, location.x, location.y, key, flags)
      if kind == 2 && type < 0 {
        let page = brick_link_page(document, location.x, location.y)
        if page >= 0 { deliver { [self] in onNavigate?(Int(page)) } }
        let uri = string(brick_link_uri(document, location.x, location.y))
        if !uri.isEmpty { deliver { [self] in onURI?(uri) } }
      }
      // Drag events are coalesced above. Only active form fields need a
      // raster update while dragging; page text uses the canvas overlay.
      if kind != 0 || (flags & 64 != 0 && brick_edit_state(document).flags & 1 != 0) {
        paint(document: document)
      }
    }
    if kind == 0 { worker.enqueueLatest(key: batch, work) } else { worker.enqueue(work) }
  }
  private func emitSelection(_ document: OpaquePointer, start: Int? = nil, length: Int? = nil) {
    let first = start ?? textStart ?? 0
    let count = length ?? textLength
    guard count > 0 else { return }
    // Keep the drag origin separately; the selected range is the sorted range.
    selectedRange = (first, count)
    textLength = count
    let text = string(brick_text_content(document, Int32(first), Int32(count)))
    let buffer = brick_text_rects(document, Int32(first), Int32(count))
    defer { brick_free_buffer(buffer) }
    var raw: [CGRect] = [], mapped: [CGRect] = []
    if let data = buffer.data {
      let rects = UnsafeRawPointer(data).bindMemory(to: BrickRect.self, capacity: buffer.length / MemoryLayout<BrickRect>.stride)
      for i in 0..<(buffer.length / MemoryLayout<BrickRect>.stride) {
        let r = rects[i], view = brick_view_rect(document, r)
        raw.append(CGRect(x: r.x, y: r.y, width: r.width, height: r.height))
        mapped.append(CGRect(x: view.x, y: view.y, width: view.width, height: view.height))
      }
    }
    let passage = TextPassage(page: pageIndex, start: first, length: count, text: text, rects: raw, viewRects: mapped)
    deliver { [self] in onSelection?(passage) }
  }
  private var selectedRange: (Int, Int)?
  func clearSelection() {
    worker.enqueue { [self] in
      textStart = nil; textLength = 0; selectedRange = nil; textDragging = false
      deliver { [weak self] in self?.onSelection?(nil) }; publishEditingState()
    }
  }
  func prepareContext(at point: CGPoint, completion: @escaping () -> Void) {
    worker.enqueue { [self] in
      guard active, let document, pageLoaded else { return }
      let before = brick_edit_state(document)
      selectedRange = nil; textStart = nil; textLength = 0; textDragging = false; wordSelection = false
      deliver { [weak self] in self?.onSelection?(nil) }
      if brick_focus_text_at(document, point.x, point.y) != 0 {
        paint(document: document)
      } else {
        brick_commit(document)
        let hit = brick_text_hit(document, point.x, point.y)
        if hit >= 0 {
          let word = brick_text_word(document, hit)
          if word.length > 0 { textStart = Int(word.start); emitSelection(document, start: Int(word.start), length: Int(word.length)) }
        }
        if before.flags & 1 != 0 { paint(document: document) }
      }
      publishEditingState(); deliver(completion)
    }
  }
  func enrich(_ anchor: PassageAnchor, completion: @escaping (PassageAnchor) -> Void) {
    worker.enqueue { [self] in
      var value = anchor
      if let document, pageIndex == anchor.page, pageLoaded, anchor.length > 0 {
        value.prefix = string(brick_text_content(document, Int32(max(0, anchor.start - 40)), Int32(min(40, anchor.start))))
        value.suffix = string(brick_text_content(document, Int32(anchor.start + anchor.length), 40))
      }
      deliver { completion(value) }
    }
  }
  func locate(_ anchor: PassageAnchor, completion: @escaping (PassageAnchor?) -> Void) {
    tokenLock.lock(); anchorToken += 1; let token = anchorToken; tokenLock.unlock()
    worker.enqueue { [self] in
      guard let document else { deliver { completion(nil) }; return }
      let pages = Int(brick_page_count(document))
      if anchor.quote.isEmpty { deliver { completion(anchor.page < pages ? anchor : nil) }; return }
      let guarded: (PassageAnchor?) -> Void = { [weak self] value in
        guard let self else { return }
        tokenLock.lock(); let current = anchorToken; tokenLock.unlock()
        if current == token { completion(value) }
      }
      locateStep(AnchorScan(anchor: anchor, token: token, pages: pages), completion: guarded)
    }
  }
  func cancelLocation() { tokenLock.lock(); anchorToken += 1; tokenLock.unlock() }
  private func locateStep(_ scan: AnchorScan, completion: @escaping (PassageAnchor?) -> Void) {
    tokenLock.lock(); let current = anchorToken; tokenLock.unlock()
    guard current == scan.token, let document else { return }
    guard scan.cursor < scan.order.count else {
      let result = scan.candidates.count == 1 ? scan.candidates.first : scan.candidates.isEmpty && scan.fallback.count == 1 ? scan.fallback.first : nil
      deliver { completion(result) }; return
    }
    let page = scan.order[scan.cursor]
    let buffer = scan.query.withUnsafeBufferPointer { brick_search_page(document, Int32(page), $0.baseAddress, 1, 32) }
    var candidates: [PassageAnchor] = []
    var fallback: [PassageAnchor] = []
    func normalized(_ value: String) -> String { value.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }
    if let data = buffer.data {
      let records = UnsafeRawPointer(data).bindMemory(to: BrickSearchRect.self, capacity: buffer.length / MemoryLayout<BrickSearchRect>.stride)
      for i in 0..<(buffer.length / MemoryLayout<BrickSearchRect>.stride) {
        let item = records[i]
        let r = CGRect(x: item.rect.x, y: item.rect.y, width: item.rect.width, height: item.rect.height)
        var anchor = scan.anchor; anchor.page = page; anchor.start = Int(item.start); anchor.rects = [r]
        if fallback.last?.start == Int(item.start) { fallback[fallback.count - 1].rects.append(r) }
        else { fallback.append(anchor) }
        if candidates.last?.start == Int(item.start) { candidates[candidates.count - 1].rects.append(r); continue }
        var raw = item.context
        let text = withUnsafeBytes(of: &raw) { String(decoding: $0.bindMemory(to: UInt16.self).prefix(Int(item.context_length)), as: UTF16.self) } as NSString
        let before = normalized(text.substring(to: min(text.length, Int(item.match_offset))))
        let expected = String(normalized(scan.anchor.prefix).suffix(16))
        if !expected.isEmpty && !before.hasSuffix(expected) { continue }
        candidates.append(anchor)
      }
    }
    brick_free_buffer(buffer)
    if scan.fallback.count < 2 { scan.fallback.append(contentsOf: fallback.prefix(2 - scan.fallback.count)) }
    if page == scan.anchor.page, let exact = candidates.first(where: { $0.start == scan.anchor.start }) {
      deliver { completion(exact) }; return
    }
    if page == scan.anchor.page, candidates.count == 1 { deliver { completion(candidates[0]) }; return }
    scan.candidates.append(contentsOf: candidates.prefix(2))
    if scan.candidates.count > 1 { deliver { completion(nil) }; return }
    scan.cursor += 1
    worker.enqueue { [self] in locateStep(scan, completion: completion) }
  }
  func highlight(_ passage: TextPassage, note: String, id: UUID = UUID(), recordUndo: Bool = true, completion: @escaping (Bool) -> Void) {
    worker.enqueue { [self] in
      guard let document, pageIndex == passage.page, pageLoaded else { deliver { completion(false) }; return }
      let rects = passage.rects.prefix(512).map { BrickRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
      let text = Array(note.prefix(16000).utf16) + [0], name = Array(id.uuidString.utf16) + [0]
      let success = rects.withUnsafeBufferPointer { r in text.withUnsafeBufferPointer { t in name.withUnsafeBufferPointer { n in
        brick_add_highlight(document, r.baseAddress, Int32(r.count), t.baseAddress, n.baseAddress) != 0
      } } }
      if success {
        if recordUndo {
          recordHighlightEdit(HighlightEdit(passage: passage, note: note, id: id))
        } else { highlightUndo = []; highlightRedo = [] }
        paint(document: document)
      }
      deliver { completion(success) }
    }
  }
  func insert(_ text: String) {
    let utf16 = Array(text.utf16) + [0]
    worker.enqueue { [self] in
      guard let document, selectedRange == nil, brick_edit_state(document).flags & 2 != 0 else { return }
      highlightRedo = []
      utf16.withUnsafeBufferPointer { brick_replace_selection(document, $0.baseAddress) }
      paint(document: document)
    }
  }
  enum Edit { case copy, cut, selectAll, deselect, deleteSelection, undo, redo }
  func edit(_ action: Edit, completion: (() -> Void)? = nil) {
    worker.enqueue { [self] in
      guard let document else { return }
      defer { publishEditingState(); if let completion { deliver(completion) } }
      let state = brick_edit_state(document)
      if let (start, length) = selectedRange, action == .copy, state.flags & 64 != 0 {
        let value = string(brick_text_content(document, Int32(start), Int32(length)))
        if !value.isEmpty { deliver { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(value, forType: .string) } }
        return
      }
      switch action {
      case .copy, .cut:
        guard selectedRange == nil, state.flags & 4 != 0, action != .cut || state.flags & 2 != 0 else { return }
        let text = string(brick_selected_text(document))
        guard !text.isEmpty else { return }
        deliver {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(text, forType: .string)
        }
        if action == .cut {
          highlightRedo = []
          [UInt16(0)].withUnsafeBufferPointer { brick_replace_selection(document, $0.baseAddress) }
        } else { return }
      case .selectAll:
        if state.flags & 1 != 0 {
          selectedRange = nil; deliver { [weak self] in self?.onSelection?(nil) }
          _ = brick_select_all(document)
        } else {
          brick_commit(document); textStart = 0; textLength = min(32768, Int(brick_text_count(document)))
          emitSelection(document); return
        }
      case .deselect:
        selectedRange = nil; textStart = nil; textLength = 0; textDragging = false
        deliver { [weak self] in self?.onSelection?(nil) }
        if state.flags & 1 != 0 {
          _ = brick_input(document, 3, 0, 0, 39, 0); _ = brick_input(document, 4, 0, 0, 39, 0)
        } else { return }
      case .deleteSelection:
        guard selectedRange == nil, state.flags & 2 != 0, state.flags & 32 != 0 else { return }
        highlightRedo = []
        [UInt16(0)].withUnsafeBufferPointer { brick_replace_selection(document, $0.baseAddress) }
      case .undo, .redo:
        let undo = action == .undo
        if state.flags & (undo ? 8 : 16) != 0 { _ = undo ? brick_undo(document) : brick_redo(document) }
        else {
          guard let change = undo ? highlightUndo.last : highlightRedo.last else { return }
          let id = Array(change.id.uuidString.utf16) + [0]
          let success: Bool
          if case .note(let previous) = change.operation {
            let text = Array((undo ? previous : change.note).utf16) + [0]
            success = text.withUnsafeBufferPointer { t in id.withUnsafeBufferPointer { i in
              brick_edit_annotation(document, Int32(change.passage.page), i.baseAddress, t.baseAddress, 0) != 0
            } }
          } else if undo != change.removesOnRedo {
            success = id.withUnsafeBufferPointer { brick_edit_annotation(document, Int32(change.passage.page), $0.baseAddress, nil, 1) != 0 }
          } else {
            let note = Array(change.note.utf16) + [0]
            let rects = change.passage.rects.map { BrickRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height) }
            success = rects.withUnsafeBufferPointer { r in note.withUnsafeBufferPointer { n in id.withUnsafeBufferPointer { i in
              brick_add_highlight_on_page(document, Int32(change.passage.page), r.baseAddress, Int32(r.count), n.baseAddress, i.baseAddress) != 0
            } } }
          }
          guard success else { return }
          if undo { highlightUndo.removeLast(); highlightRedo.append(change) }
          else { highlightRedo.removeLast(); highlightUndo.append(change) }
          deliver { [weak self] in self?.onDirty?(true); self?.onAnnotationChange?(change.passage.page) }
          if change.passage.page != pageIndex { return }
        }
      }
      paint(document: document)
    }
  }
  func copyPageText() {
    worker.enqueue { [self] in
      guard let document, pageLoaded, brick_edit_state(document).flags & 64 != 0 else { return }
      let text = string(brick_text_content(document, 0, Int32(min(32768, Int(brick_text_count(document))))))
      if !text.isEmpty { deliver { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) } }
    }
  }
  func selectedText(completion: @escaping (String) -> Void) {
    worker.enqueue { [self] in
      guard let document, pageLoaded else { deliver { completion("") }; return }
      let state = brick_edit_state(document)
      let text: String
      if let (start, length) = selectedRange, state.flags & 64 != 0 {
        text = string(brick_text_content(document, Int32(start), Int32(length)))
      } else if state.flags & 4 != 0 { text = string(brick_selected_text(document)) }
      else { text = "" }
      deliver { completion(text) }
    }
  }
  private func resolveAnnotation(_ selected: PDFAnnotation, document: OpaquePointer) -> PDFAnnotation? {
    guard selected.page == pageIndex, pageLoaded else { return nil }
    let current = annotations(document, fresh: true)
    if !selected.identifier.isEmpty {
      let matches = current.filter { $0.identifier == selected.identifier }
      return matches.first(where: { $0.index == selected.index }) ?? (matches.count == 1 ? matches[0] : nil)
    }
    return current.first { $0.index == selected.index && $0.rects == selected.rects }
  }
  func annotationNote(_ selected: PDFAnnotation, completion: @escaping (String?) -> Void) {
    worker.enqueue { [self] in
      guard let document, let found = resolveAnnotation(selected, document: document) else { deliver { completion(nil) }; return }
      let buffer = brick_annotation_note(document, Int32(found.index))
      guard buffer.width != -1 else { deliver { completion(nil) }; return }
      let note = string(buffer); deliver { completion(note) }
    }
  }
  func updateAnnotation(_ selected: PDFAnnotation, note: String?, completion: @escaping (Bool) -> Void) {
    worker.enqueue { [self] in
      guard let document, let found = resolveAnnotation(selected, document: document), found.editable else { deliver { completion(false) }; return }
      let known = (highlightUndo + highlightRedo).first { $0.id.uuidString == found.identifier }
      let oldNote = known == nil ? "" : string(brick_annotation_note(document, Int32(found.index)))
      let text = Array((note ?? "").utf16) + [0]
      let ok = text.withUnsafeBufferPointer { brick_update_annotation(document, Int32(found.index), $0.baseAddress, note == nil ? 1 : 0) != 0 }
      if ok {
        if let known {
          recordHighlightEdit(HighlightEdit(passage: known.passage, note: note ?? oldNote, id: known.id,
            operation: note == nil ? .deletion : .note(oldNote)))
        } else { highlightUndo = []; highlightRedo = [] }
        paint(document: document)
      }
      deliver { completion(ok) }
    }
  }
  // Called on the engine thread. Static documents schedule no wakeups.
  private func scheduleTimer() {
    let delay = active && pageLoaded && !timersPaused ? document.map { brick_timer_delay($0) } ?? -1 : -1
    let deadline = ProcessInfo.processInfo.systemUptime + Double(max(0, delay)) / 1000
    deliver { [weak self] in
      guard let self else { return }
      if delay >= 0, let timerDeadline, timerDeadline <= deadline { return }
      timerWork?.cancel(); timerWork = nil
      timerDeadline = nil
      guard delay >= 0 else { return }
      let work = DispatchWorkItem { [weak self] in
        guard let self else { return }
        timerWork = nil; timerDeadline = nil; tick()
      }
      timerWork = work
      timerDeadline = deadline
      DispatchQueue.main.asyncAfter(deadline: .now() + max(0, deadline - ProcessInfo.processInfo.systemUptime), execute: work)
    }
  }
  private func tick() {
    worker.enqueue { [self] in
      if active, pageLoaded, !timersPaused, let document, brick_tick(document) != 0, pixelSize.width > 0 {
        paint(document: document)
      } else { scheduleTimer() }
    }
  }
  func pauseTimers(_ paused: Bool) {
    worker.enqueue { [self] in timersPaused = paused; scheduleTimer() }
  }
  func fieldValue(_ name: String, completion: @escaping (String) -> Void) {
    worker.enqueue { [self] in
      guard let document else { return }
      let value = name.withCString { string(brick_field_value(document, $0)) }
      deliver { completion(value) }
    }
  }
  func save(to url: URL, markSaved: Bool = true, completion: @escaping (Error?) -> Void) {
    worker.enqueue { [self] in
      guard let document else { return }
      let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).pdf")
      guard brick_save_file(document, temporary.path) != 0 else {
        deliver {
          completion(
            NSError(
              domain: "Brick.PDF", code: 1,
              userInfo: [NSLocalizedDescriptionKey: "Couldn’t save the PDF."]))
        }
        return
      }
      do {
        guard Darwin.rename(temporary.path, url.path) == 0 else {
          throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
        if brick_dirty(document) != 0 { hasMutations = true }
        if markSaved { brick_mark_saved(document) }
        publishEditingState()
        deliver { [self] in
          if markSaved { onDirty?(false) }
          completion(nil)
        }
      } catch { try? FileManager.default.removeItem(at: temporary); deliver { completion(error) } }
    }
  }
  private func string(_ buffer: BrickBuffer) -> String {
    defer { brick_free_buffer(buffer) }
    guard let ptr = buffer.data else { return "" }
    return String(decoding: UnsafeBufferPointer(start: ptr, count: buffer.length), as: UTF8.self)
  }
  func setActive(_ value: Bool, cancelSearch: Bool = true) {
    if !value {
      cancelPreviews()
      _ = nextToken()
      if cancelSearch { self.cancelSearch() }
    }
    worker.enqueue { [self] in
      active = value
      defer { scheduleTimer() }
      if !value, let document {
        brick_suspend(document)
        pageLoaded = false
        let dirty = brick_dirty(document) != 0
        deliver { [self] in onDirty?(dirty) }
      }
      publishEditingState()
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
    let now = CFAbsoluteTimeGetCurrent()
    if complete || now - scan.lastDelivery >= 0.1 || (!scan.deliveredFirstHit && !scan.hits.isEmpty) {
      scan.lastDelivery = now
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
      if dirty { hasMutations = true }
      deliver { completion(dirty) }
    }
  }
  func needsExportSnapshot(_ completion: @escaping (Bool) -> Void) {
    worker.enqueue { [self] in
      if let document { brick_commit(document); if brick_dirty(document) != 0 { hasMutations = true } }
      let result = hasMutations
      deliver { completion(result) }
    }
  }
  func editAnnotation(id: UUID, page: Int, note: String?, completion: @escaping (Bool) -> Void) {
    worker.enqueue { [self] in
      guard let document else { deliver { completion(false) }; return }
      let name = Array(id.uuidString.utf16) + [0], text = Array((note ?? "").utf16) + [0]
      let ok = name.withUnsafeBufferPointer { n in text.withUnsafeBufferPointer { t in
        brick_edit_annotation(document, Int32(page), n.baseAddress, t.baseAddress, note == nil ? 1 : 0) != 0
      } }
      if ok {
        hasMutations = true
        highlightUndo = []; highlightRedo = []; publishEditingState()
        if note == nil && pageLoaded && pageIndex == page { paint(document: document) }
        else { deliver { [self] in onDirty?(true) } }
      }
      deliver { completion(ok) }
    }
  }
  func shutdown(completion: @escaping () -> Void) {
    _ = nextToken()
    cancelLocation()
    cancelSearch()
    cancelPreviews()
    worker.enqueue { [self] in
      if let document {
        brick_close(document)
        self.document = nil
      }
      pageLoaded = false; annotationCache = []; highlightUndo = []; highlightRedo = []
      publishEditingState()
      scheduleTimer()
      RunLoop.main.perform(inModes: [.default, .modalPanel, .eventTracking], block: completion)
    }
  }
}
