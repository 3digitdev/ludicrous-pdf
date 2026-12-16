import Foundation
import CoreGraphics

@main struct PDFPageLayoutTests {
  static func main() {
    var layout = PDFPageLayout(); layout.count = 1926
    let viewport = CGSize(width: 900, height: 800)
    precondition(PDFPageMode.facing.adjacentPage(to: 0, forward: true) == 2)
    precondition(PDFPageMode.continuousFacing.adjacentPage(to: 1, forward: true) == 2)
    precondition(PDFPageMode.facing.adjacentPage(to: 2, forward: false) == 0)
    precondition(PDFPageMode.single.adjacentPage(to: 2, forward: true) == 3)
    for mode in PDFPageMode.allCases {
      layout.mode = mode; layout.arrange(page: 1000, zoom: 1, viewport: viewport)
      let valid = layout.frames.filter { !$0.isNull }
      precondition(valid.count == (mode.isContinuous ? 1926 : mode.isFacing ? 2 : 1))
      let rect = layout.frames[1000]
      let visible = layout.visiblePages(in: rect)
      precondition(visible.contains(1000) && visible.count <= 12)
      if mode.isFacing {
        precondition(layout.frames[1000].maxX < layout.frames[1001].minX)
        precondition(layout.frames[1000].minY == layout.frames[1001].minY)
      }
    }
    layout.mode = .continuousFacing; layout.count = 3
    layout.arrange(page: 0, zoom: (viewport.width - 64) / 1224, viewport: viewport)
    precondition(layout.contentSize.width == viewport.width, "Fit width must not create a fractional horizontal scrollbar")
    layout.sizes[1] = CGSize(width: 792, height: 612)
    layout.arrange(page: 0, zoom: 0.5, viewport: viewport)
    precondition(layout.frames[2].minY > layout.frames[0].maxY)
    precondition(layout.frames[2].maxX <= layout.contentSize.width)
    layout.count = 1926; layout.mode = .continuous
    layout.arrange(page: 0, zoom: 0.001, viewport: viewport)
    precondition(layout.visiblePages(in: CGRect(origin: .zero, size: viewport)).count <= 12)
    let raw = CGRect(x: 72, y: 600, width: 100, height: 30)
    for turn in 0..<4 {
      let size = turn % 2 == 0 ? CGSize(width: 612, height: 792) : CGSize(width: 792, height: 612)
      let rect = PDFPageLayout.normalized(raw, size: size, rotation: turn)
      precondition(rect.minX >= 0 && rect.minY >= 0 && rect.maxX <= 1 && rect.maxY <= 1)
    }
    print("PASS continuous/single and facing geometry, mixed sizes, odd spreads, bounded visibility, and rotated overlays")
  }
}
