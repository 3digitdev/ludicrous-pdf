import AppKit

private final class LayoutGestureEvent: NSEvent {
  var gesture: NSEvent.EventType = .magnify
  var amount: CGFloat = 0
  var keys: NSEvent.ModifierFlags = []
  var point = CGPoint.zero
  override var type: NSEvent.EventType { gesture }
  override var magnification: CGFloat { amount }
  override var scrollingDeltaY: CGFloat { amount }
  override var hasPreciseScrollingDeltas: Bool { true }
  override var modifierFlags: NSEvent.ModifierFlags { keys }
  override var locationInWindow: NSPoint { point }
  override var phase: NSEvent.Phase { .changed }
}

/// Uses native view event handlers; synthetic gestures do not replace hardware QA.
final class PageLayoutSmoke {
  private let reader: ReaderWindow
  private let output: URL
  private let completion: ([String: Any]) -> Void
  private var switches: [Double] = []
  private var highZoomBytes = 0
  private var deadline = ProcessInfo.processInfo.systemUptime + 40
  var onIdle: (() -> Void)?
  init(reader: ReaderWindow, output: URL, completion: @escaping ([String: Any]) -> Void) {
    self.reader = reader; self.output = output; self.completion = completion
  }
  private func ready(_ then: @escaping () -> Void) {
    precondition(ProcessInfo.processInfo.systemUptime < deadline, "Page images failed to settle")
    if reader.pageImagesReady { then() }
    else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [self] in ready(then) } }
  }
  func run() { reader.go(to: 0); ready { self.mode(0) } }
  private func mode(_ step: Int) {
    let combinations = [(false, true), (true, true), (true, false), (false, false), (true, true)]
    guard step < combinations.count else { navigation(0); return }
    let start = ProcessInfo.processInfo.systemUptime
    let value = combinations[step]
    reader.setPageMode(continuous: value.0, facing: value.1)
    ready { [self] in
      precondition(reader.pageMode.isContinuous == value.0 && reader.pageMode.isFacing == value.1)
      precondition(reader.residentPageCount <= 12 && reader.residentPixelCount <= Int(reader.renderPixelBudget))
      switches.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
      if step == 0 && CommandLine.arguments.contains("--layout-form-smoke") { editFacingField { self.mode(step + 1) } }
      else { mode(step + 1) }
    }
  }
  private func editFacingField(_ done: @escaping () -> Void) {
    let canvas = reader.canvas
    guard let frame = canvas.pageFrames[1] else { preconditionFailure("Facing page must be visible") }
    let unit = PDFPageLayout.normalized(CGRect(x: 52, y: 300, width: 240, height: 26), size: CGSize(width: 792, height: 612), rotation: 0)
    let point = canvas.convert(CGPoint(x: frame.minX + unit.midX * frame.width, y: frame.minY + unit.midY * frame.height), to: nil)
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
      let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: reader.presentationWindow!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
      if type == .leftMouseDown { canvas.mouseDown(with: event) } else { canvas.mouseUp(with: event) }
    }
    precondition(reader.currentPage == 1)
    reader.engine.edit(.selectAll); reader.engine.insert("Facing Form Test")
    reader.engine.save(to: output.deletingPathExtension().appendingPathExtension("saved.pdf")) { error in
      precondition(error == nil)
      self.reader.engine.fieldValue("Other") { value in
        precondition(value == "Facing Form Test", "Clicking a facing preview must route input to that page")
        print("PASS clicking and editing a form on the facing page preserves values in a saved copy")
        done()
      }
    }
  }
  private func navigation(_ step: Int) {
    let count = reader.info!.pages
    let targets = [count / 2, count - 1, 0]
    guard step < targets.count else { gestures(); return }
    reader.go(to: targets[step])
    ready { [self] in
      precondition(reader.currentPage == targets[step])
      precondition(reader.canvas.pageRect.intersects(reader.scroll.contentView.bounds))
      precondition(reader.residentPageCount <= 12 && reader.residentPixelCount <= Int(reader.renderPixelBudget))
      navigation(step + 1)
    }
  }
  private func gestures() {
    let point = reader.scroll.convert(CGPoint(x: reader.scroll.bounds.midX, y: reader.scroll.bounds.midY), to: nil)
    let control = LayoutGestureEvent(); control.gesture = .scrollWheel; control.keys = .control; control.amount = 20; control.point = point
    let before = reader.zoomFactor
    reader.scroll.scrollWheel(with: control)
    precondition(reader.zoomFactor > before)
    let command = LayoutGestureEvent(); command.gesture = .scrollWheel; command.keys = .command; command.amount = -20; command.point = point
    reader.scroll.scrollWheel(with: command)
    precondition(abs(reader.zoomFactor - before) < 0.001)
    let pinch = LayoutGestureEvent(); pinch.amount = 0.01; pinch.point = point
    let frames = reader.displayedFrameCount
    for _ in 0..<30 { reader.scroll.magnify(with: pinch) }
    precondition(reader.zoomFactor > before)
    ready { [self] in
      precondition(reader.displayedFrameCount - frames <= 2, "Gesture bursts should coalesce into a final raster")
      print("PASS independent continuous/facing controls, first/middle/last navigation, Ctrl/Cmd-scroll and pinch event routing")
      print("PASS thirty pinch updates coalesce; retained page images stay within count/pixel budgets")
      highZoom()
    }
  }
  private func highZoom() {
    let point = CGPoint(x: reader.scroll.bounds.midX, y: reader.scroll.bounds.midY)
    reader.gestureZoom(5 / reader.zoomFactor, at: point, ended: true)
    ready { [self] in
      precondition(reader.residentPixelCount <= Int(reader.renderPixelBudget))
      highZoomBytes = reader.residentPixelCount * 4
      reader.go(to: min(1, reader.info!.pages - 1))
      ready { [self] in
        precondition(reader.canvas.pageRect.intersects(reader.scroll.contentView.bounds), "High-zoom navigation must reveal the facing page")
        reader.fitWidth()
        ready { [self] in
          reader.rotateRight()
          ready { [self] in
            reader.resetRotation()
            ready { [self] in releaseAndResume() }
          }
        }
      }
    }
  }
  private func releaseAndResume() {
    reader.go(to: reader.info!.pages / 2)
    ready { self.releaseCurrentPosition() }
  }
  private func releaseCurrentPosition() {
    let position = reader.capturePosition()
    reader.setPresentationVisible(false)
    precondition(reader.residentPageCount == 0 && reader.residentPixelCount == 0)
    reader.setPresentationVisible(true); reader.restorePosition(position)
    ready { [self] in
      precondition(reader.pageMode == .continuousFacing)
      let restored = reader.capturePosition()
      precondition(restored.page == position.page && abs((restored.pageOffsetY ?? 0) - (position.pageOffsetY ?? 0)) < 0.01)
      try! reader.snapshot(to: output)
      print("PASS inactive pages release bitmaps and resume layout/position")
      let metrics: [String: Any] = ["pages": reader.info!.pages, "layout_ms": switches,
        "high_zoom_bitmap_bytes": highZoomBytes,
        "resident_pages": reader.residentPageCount, "resident_bitmap_bytes": reader.residentPixelCount * 4]
      if CommandLine.arguments.contains("--layout-performance") {
        onIdle?(); print("LAYOUT_PHASE idle"); reportTandemMemory("idle", prefix: "LAYOUT")
        DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [self] in
          reader.setPresentationVisible(false)
          reader.engine.shutdown { [self] in
            print("LAYOUT_PHASE released"); reportTandemMemory("released", prefix: "LAYOUT")
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [self] in completion(metrics) }
          }
        }
      } else { completion(metrics) }
    }
  }
}
