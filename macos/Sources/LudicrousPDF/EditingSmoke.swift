import AppKit

/// Focused native editing checks; only runs with diagnostic command-line flags.
final class EditingSmoke {
  private let readers: [ReaderWindow]
  private let output: URL
  private let completion: ([String: Any]) -> Void
  private var selectionTimes: [Double] = []
  private var selectionFrames: [Int] = []
  private var copiedCharacters: [Int] = []
  private var previousClipboard: [NSPasteboardItem] = []
  private var lastClipboardChange = -1
  var onIdle: (() -> Void)?
  private var reader: ReaderWindow { readers[0] }
  init(readers: [ReaderWindow], output: URL, completion: @escaping ([String: Any]) -> Void) {
    self.readers = readers; self.output = output; self.completion = completion
    previousClipboard = (NSPasteboard.general.pasteboardItems ?? []).map { item in
      let saved = NSPasteboardItem()
      for type in item.types { if let data = item.data(forType: type) { saved.setData(data, forType: type) } }
      return saved
    }
  }
  private func restoreClipboard() {
    guard NSPasteboard.general.changeCount == lastClipboardChange else { return }
    NSPasteboard.general.clearContents()
    if !previousClipboard.isEmpty { NSPasteboard.general.writeObjects(previousClipboard) }
    previousClipboard = []
  }
  private func barrier(_ then: @escaping () -> Void) { reader.engine.fieldValue("Name") { _ in then() } }
  private func enabled(_ canvas: PageCanvas, _ selector: Selector) -> Bool {
    canvas.validateMenuItem(NSMenuItem(title: "", action: selector, keyEquivalent: ""))
  }
  private func send(_ selector: Selector) {
    precondition(NSApp.sendAction(selector, to: nil, from: nil), "Editing action must resolve through the responder chain")
  }
  private func contextMenu() -> NSMenu {
    let event = NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [],
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: reader.presentationWindow!.windowNumber,
      context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    return reader.canvas.menu(for: event)!
  }
  func run() {
    if CommandLine.arguments.contains("--editing-performance") { selectDocument(0); return }
    reader.onFirstFrame = { [self] in
      reader.presentationWindow?.makeFirstResponder(reader.canvas)
      reader.engine.edit(.selectAll) { [self] in
        let canvas = reader.canvas
        precondition(canvas.passage?.text.contains("dragon") == true)
        precondition(enabled(canvas, #selector(PageCanvas.copy(_:))) && !enabled(canvas, #selector(PageCanvas.cut(_:))))
        send(#selector(PageCanvas.copy(_:)))
        precondition(NSPasteboard.general.string(forType: .string) == canvas.passage?.text)
        let menu = contextMenu()
        precondition(menu.item(withTitle: "Copy")!.isEnabled && !menu.item(withTitle: "Cut")!.isEnabled)
        let highlight = menu.item(withTitle: "Highlight")!
        precondition(highlight.isEnabled && NSApp.sendAction(highlight.action!, to: highlight.target, from: highlight))
        barrier { [self] in highlightUndoRedo() }
      }
    }
    reader.go(to: 0)
  }
  private func highlightUndoRedo() {
    precondition(reader.canvas.annotations.count == 1 && reader.canvas.passage == nil)
    precondition(enabled(reader.canvas, #selector(PageCanvas.undo(_:))))
    send(#selector(PageCanvas.undo(_:)))
    barrier { [self] in
      precondition(reader.canvas.annotations.isEmpty)
      send(#selector(PageCanvas.redo(_:)))
      barrier { [self] in
        precondition(reader.canvas.annotations.count == 1)
        let annotation = reader.canvas.annotations[0]
        reader.engine.updateAnnotation(annotation, note: "A saved highlight note") { [self] ok in
          precondition(ok)
          reader.canvas.selectedAnnotation = reader.canvas.annotations[0]
          reader.passageAction("copyAnnotationNote")
          barrier { [self] in
            precondition(NSPasteboard.general.string(forType: .string) == "A saved highlight note")
            send(#selector(PageCanvas.undo(_:)))
            barrier { [self] in
              reader.engine.annotationNote(reader.canvas.annotations[0]) { [self] note in
                precondition(note == "")
                send(#selector(PageCanvas.redo(_:)))
                barrier { [self] in
                  print("PASS document Copy, contextual annotation state, highlight creation/undo/redo, and note copy/edit/undo")
                  editForm()
                }
              }
            }
          }
        }
      }
    }
  }
  private func editForm() {
    let unit = PDFPageLayout.normalized(CGRect(x: 52, y: 535, width: 240, height: 26), size: CGSize(width: 612, height: 792), rotation: 0)
    reader.engine.prepareContext(at: CGPoint(x: unit.midX, y: unit.midY)) { [self] in
      reader.engine.edit(.selectAll) { [self] in
        let canvas = reader.canvas
        precondition(enabled(canvas, #selector(PageCanvas.cut(_:))) && enabled(canvas, #selector(PageCanvas.paste(_:))))
        precondition(contextMenu().item(withTitle: "Cut")!.isEnabled && contextMenu().item(withTitle: "Paste")!.isEnabled)
        send(#selector(PageCanvas.copy(_:)))
        barrier { [self] in
          precondition(NSPasteboard.general.string(forType: .string) == "Ada")
          send(#selector(PageCanvas.cut(_:)))
          barrier { [self] in
            precondition(reader.canvas.editingState.canUndo)
            send(#selector(PageCanvas.undo(_:)))
            reader.engine.edit(.selectAll) { [self] in
              send(#selector(PageCanvas.copy(_:)))
              barrier { [self] in
                precondition(NSPasteboard.general.string(forType: .string) == "Ada")
                NSPasteboard.general.clearContents(); NSPasteboard.general.setString("Mira", forType: .string)
                send(#selector(PageCanvas.pasteAsPlainText(_:)))
                reader.engine.edit(.selectAll) { [self] in
                  send(#selector(PageCanvas.delete(_:)))
                  barrier { [self] in
                    precondition(!reader.canvas.editingState.formSelection)
                    send(#selector(PageCanvas.paste(_:)))
                    reader.engine.save(to: output.deletingPathExtension().appendingPathExtension("saved.pdf")) { [self] error in
                      precondition(error == nil)
                      reader.engine.fieldValue("Name") { [self] value in
                        precondition(value == "Mira")
                        try! reader.snapshot(to: output.deletingPathExtension().appendingPathExtension("highlight.png"))
                        print("PASS form Cut/Copy/Paste, Delete, Select All, and Undo through native menu actions; saved field value")
                        nativeTextbox()
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
  private func nativeTextbox() {
    reader.focusSearch()
    reader.searchField.stringValue = "Native textbox"
    reader.searchField.selectText(nil)
    precondition((NSApp.target(forAction: #selector(PageCanvas.copy(_:))) as? PageCanvas) !== reader.canvas)
    send(#selector(PageCanvas.copy(_:)))
    precondition(NSPasteboard.general.string(forType: .string) == "Native textbox")
    lastClipboardChange = NSPasteboard.general.changeCount
    precondition((NSApp.target(forAction: #selector(PageCanvas.undo(_:))) as? PageCanvas) !== reader.canvas)
    reader.search("") { [self] in
      reader.hideSearch()
      reader.canvas.selectedAnnotation = reader.canvas.annotations.first
      reader.passageAction("deleteAnnotation")
      barrier { [self] in
        precondition(reader.canvas.annotations.isEmpty)
        send(#selector(PageCanvas.undo(_:)))
        barrier { [self] in
          precondition(reader.canvas.annotations.count == 1)
          send(#selector(PageCanvas.redo(_:)))
          barrier { [self] in saveDeleted() }
        }
      }
    }
  }
  private func saveDeleted() {
    precondition(reader.canvas.annotations.isEmpty)
    reader.engine.save(to: output.deletingPathExtension().appendingPathExtension("deleted.pdf")) { [self] error in
          precondition(error == nil)
          print("PASS native textbox responder routing and highlight delete/undo/redo")
          try! reader.snapshot(to: output)
          restoreClipboard()
          completion(["editing_checks": "passed"])
    }
  }
  private func selectDocument(_ index: Int) {
    guard readers.indices.contains(index) else { finishPerformance(); return }
    let current = readers[index]
    current.onFirstFrame = { [self] in
      current.engine.prepareContext(at: CGPoint(x: -1, y: -1)) { [self] in
        current.engine.edit(.selectAll) { [self] in
          guard let passage = current.canvas.passage, let first = passage.viewRects.first else { preconditionFailure("Representative page must have selectable text") }
          current.presentationWindow?.makeFirstResponder(current.canvas)
          let box = current.canvas.rectForMatch(first)
          let start = ProcessInfo.processInfo.systemUptime, frames = current.displayedFrameCount
          func event(_ type: NSEvent.EventType, _ fraction: CGFloat) -> NSEvent {
            let p = current.canvas.convert(CGPoint(x: box.minX + 2 + max(0, box.width - 4) * fraction, y: box.midY), to: nil)
            return NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
              windowNumber: current.presentationWindow!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
          }
          current.canvas.mouseDown(with: event(.leftMouseDown, 0))
          for step in 1...100 { current.canvas.mouseDragged(with: event(.leftMouseDragged, CGFloat(step) / 100)) }
          current.canvas.mouseUp(with: event(.leftMouseUp, 1))
          current.engine.fieldValue("unused") { [self] _ in
            guard let text = current.canvas.passage?.text, !text.isEmpty else { preconditionFailure("Drag must select document text") }
            current.canvas.copy(nil)
            precondition(NSPasteboard.general.string(forType: .string) == text)
            lastClipboardChange = NSPasteboard.general.changeCount
            precondition(!enabled(current.canvas, #selector(PageCanvas.cut(_:))))
            selectionTimes.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            selectionFrames.append(current.displayedFrameCount - frames); copiedCharacters.append(text.count)
            selectDocument(index + 1)
          }
        }
      }
    }
    current.window?.tabGroup?.selectedWindow = current.window
    current.window?.makeKeyAndOrderFront(nil)
    current.go(to: (current.info?.pages ?? 0) > 100 ? 8 : 0)
  }
  private func finishPerformance() {
    let metrics: [String: Any] = ["selection_ms": selectionTimes, "selection_frames": selectionFrames,
      "copied_characters": copiedCharacters, "pages": readers.map { $0.info?.pages ?? 0 }]
    onIdle?(); print("EDITING_PHASE idle"); reportTandemMemory("idle", prefix: "EDITING")
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in
      var remaining = readers.count
      for reader in readers {
        reader.setPresentationVisible(false)
        reader.engine.shutdown { [self] in
          remaining -= 1
          if remaining == 0 {
            print("EDITING_PHASE released"); reportTandemMemory("released", prefix: "EDITING")
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [self] in restoreClipboard(); completion(metrics) }
          }
        }
      }
    }
  }
}
