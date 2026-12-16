import AppKit

// Render from the original on every build so the adjustment never accumulates.
let source = URL(fileURLWithPath: CommandLine.arguments[1])
let output = URL(fileURLWithPath: CommandLine.arguments[2])
guard let image = NSBitmapImageRep(data: try Data(contentsOf: source)),
      image.bitsPerSample == 8, image.samplesPerPixel == 4, image.bitsPerPixel == 32,
      image.hasAlpha, !image.isPlanar, let pixels = image.bitmapData else {
  fatalError("Expected an 8-bit RGBA icon")
}
let alphaFirst = image.bitmapFormat.contains(.alphaFirst)
let premultiplied = !image.bitmapFormat.contains(.alphaNonpremultiplied)
for y in 0..<image.pixelsHigh {
  let row = pixels.advanced(by: y * image.bytesPerRow)
  for x in 0..<image.pixelsWide {
    let pixel = row.advanced(by: x * 4)
    let rgb = pixel.advanced(by: alphaFirst ? 1 : 0)
    let ceiling = premultiplied ? pixel[alphaFirst ? 0 : 3] : 255
    let peak = max(rgb[0], rgb[1], rgb[2])
    guard peak < ceiling else { continue }
    // Use one multiplier per pixel to preserve RGB ratios. Boost midtones
    // by up to 20 levels and taper to zero at white to avoid clipping.
    let gain = 1 + 0.32 * (1 - Double(peak) / Double(ceiling))
    for channel in 0..<3 {
      rgb[channel] = UInt8((Double(rgb[channel]) * gain).rounded())
    }
  }
}
try image.representation(using: .png, properties: [:])!.write(to: output)
