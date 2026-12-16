import AppKit

final class PDFScrollView: NSScrollView {
  var onZoom: ((CGFloat, CGPoint, Bool) -> Void)?
  override func scrollWheel(with event: NSEvent) {
    if !event.modifierFlags.intersection([.command, .control]).isEmpty {
      let delta = max(-0.35, min(0.35, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.008 : 0.08)))
      onZoom?(exp(delta), convert(event.locationInWindow, from: nil), event.phase == .ended)
      return
    }
    super.scrollWheel(with: event)
  }
  override func magnify(with event: NSEvent) {
    onZoom?(max(0.1, 1 + event.magnification), convert(event.locationInWindow, from: nil),
      event.phase == .ended || event.phase == .cancelled)
  }
}
