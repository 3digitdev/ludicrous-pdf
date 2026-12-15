import AppKit
import CBrick

private struct CheckFailed: Error, CustomStringConvertible { let description: String }
private func require(_ value: @autoclosure () -> Bool, _ message: String) throws {
  if !value() { throw CheckFailed(description: message) }
  print("PASS \(message)")
}
private func value(_ buffer: BrickBuffer) -> String {
  defer { brick_free_buffer(buffer) }
  guard let ptr = buffer.data else { return "" }
  return String(decoding: UnsafeBufferPointer(start: ptr, count: buffer.length), as: UTF8.self)
}
private func setText(_ document: OpaquePointer, field: String, text: String) throws {
  try require(brick_focus_field(document, field) != 0, "Focus field \(field)")
  _ = brick_select_all(document)
  (Array(text.utf16) + [0]).withUnsafeBufferPointer {
    brick_replace_selection(document, $0.baseAddress)
  }
}
func runSelfTests() throws {
  let args = CommandLine.arguments
  guard let index = args.firstIndex(of: "--self-test"), args.count > index + 4 else {
    throw CheckFailed(
      description:
        "Usage: LudicrousPDF --self-test <book.pdf> <sheet.pdf> <stress.pdf> <scripted-fixture.pdf>")
  }
  let book = args[index + 1]
  let sheet = args[index + 2]
  let stress = args[index + 3]
  let fixture = args[index + 4]
  let host = BrickHost(
    context: nil, navigate: nil, uri: nil,
    alert: { _, message, _, _ in
      print("JS ALERT \(message.map(String.init(cString:)) ?? "")")
      return 1
    })
  try require(brick_open("/nonexistent/brick.pdf", nil, host) == nil, "Missing file fails cleanly")
  for (path, pages) in [(book, 642), (stress, 1926)] {
    guard let document = brick_open(path, nil, host) else {
      throw CheckFailed(description: "Open \(path)")
    }
    defer { brick_close(document) }
    try require(brick_page_count(document) == pages, "\(pages)-page PDF opens")
    try require(brick_outline_count(document) >= 1292, "Embedded outline available")
    try require(
      brick_select_page(document, -1) == 0 && brick_select_page(document, Int32(pages)) == 0,
      "Invalid page indices rejected")
    for page in [0, pages / 2, pages - 1] {
      try require(brick_select_page(document, Int32(page)) != 0, "Select page \(page+1)")
      let buffer = brick_render(document, 900, 1200)
      try require(buffer.length == 4 * 900 * 1200, "Render page \(page+1)")
      brick_free_buffer(buffer)
    }
  }
  guard let document = brick_open(sheet, nil, host) else {
    throw CheckFailed(description: "Open character sheet")
  }
  try require(brick_select_page(document, 0) != 0, "Character sheet page opens")
  try setText(document, field: "Genere", text: "Ludicrous PDF Test")
  _ = brick_select_page(document, 1)
  _ = brick_select_page(document, 0)
  try require(
    value(brick_field_value(document, "Genere")) == "Ludicrous PDF Test",
    "Form value commits across navigation")
  try require(brick_dirty(document) != 0, "Form edit marks document modified")
  let saved = brick_save(document)
  guard let ptr = saved.data else { throw CheckFailed(description: "Save returned no data") }
  let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    .appendingPathComponent("tmp/mvp-filled-sheet.pdf")
  try Data(bytes: ptr, count: saved.length).write(to: output, options: .atomic)
  brick_free_buffer(saved)
  brick_close(document)
  guard let reopened = brick_open(output.path, nil, host) else {
    throw CheckFailed(description: "Reopen saved sheet")
  }
  _ = brick_select_page(reopened, 0)
  try require(
    value(brick_field_value(reopened, "Genere")) == "Ludicrous PDF Test",
    "Saved form value survives reopening")
  brick_close(reopened)
  guard let scripted = brick_open(fixture, nil, host) else {
    throw CheckFailed(description: "Open JS fixture")
  }
  _ = brick_select_page(scripted, 0)
  try require(
    value(brick_field_value(scripted, "Genere")) == "JavaScript enabled",
    "V8 executes document JavaScript")
  try setText(scripted, field: "PImax", text: "9")
  _ = brick_focus_field(scripted, "Genere")
  try require(
    value(brick_field_value(scripted, "PVmax")) == "18", "V8 executes form calculation on commit")
  brick_close(scripted)
  print("All native core checks passed.")
}
