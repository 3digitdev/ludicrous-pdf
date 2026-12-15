import AppKit

enum AppColors {
  static let highlightColor = NSColor(srgbRed: 1, green: 0.76, blue: 0.57, alpha: 1)
  static let highlight = highlightColor.withAlphaComponent(0.32)
  static let activeHighlight = highlightColor.withAlphaComponent(0.48)
}
