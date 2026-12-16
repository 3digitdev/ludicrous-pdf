import AppKit
import Darwin

func reportTandemMemory(_ phase: String, prefix: String = "TANDEM") {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
  let status = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  if status == KERN_SUCCESS { print("\(prefix)_MEMORY \(phase) \(info.phys_footprint)") }
}

/// Native integration checks; never runs during ordinary app use.
final class TandemSmoke {
  private let session: TandemSession
  private let full: Bool
  private let output: URL
  private let completion: ([String: Any]) -> Void
  private var switches: [Double] = []
  private var heartbeat: Timer?
  private var lastBeat = ProcessInfo.processInfo.systemUptime
  private var stall: Double = 0
  private var matches = 0
  var onIdle: (() -> Void)?
  init(session: TandemSession, full: Bool, output: URL, completion: @escaping ([String: Any]) -> Void) {
    self.session = session; self.full = full; self.output = output; self.completion = completion
  }
  func run(query: String) {
    if CommandLine.arguments.contains("--tandem-page-layouts") {
      for reader in session.readers { reader.setPageMode(continuous: true, facing: true) }
    }
    heartbeat = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
      guard let self else { return }
      let now = ProcessInfo.processInfo.systemUptime
      stall = max(stall, (now - lastBeat - 0.025) * 1000); lastBeat = now
    }
    session.readers[0].search(query, scope: 2) { [weak self] in
      guard let self else { return }
      matches = session.totalSearchMatches
      precondition(matches > 0, "Scoped Tandem search must produce results")
      waitForFrames {
        if self.full {
          try? self.session.readers[0].snapshot(to: self.output.deletingPathExtension().appendingPathExtension("both.png"))
        }
        self.session.readers.forEach { $0.hideSearch() }
        if self.full {
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            self.session.readers[0].engine.fieldValue("Name") { value in
              precondition(value == "Timer Test", "Registered PDF timer must wake the engine and execute JavaScript")
              print("PASS scheduled document JavaScript timer updates a form without polling")
              self.selectAndLink()
            }
          }
        } else { self.cycle(0) }
      }
    }
  }
  private func waitForFrames(_ ready: @escaping () -> Void) {
    if session.framesAreReady { ready() } else { session.onFramesReady = ready }
  }
  private func selectWord(in index: Int, done: @escaping (TextPassage) -> Void) {
    guard let result = session.searchResultRows.first(where: { $0.document == index }), let rect = result.hit.rects.first else {
      preconditionFailure("Both fixture PDFs must have searchable text")
    }
    let reader = session.readers[index]
    session.activate(reader)
    reader.showAnchor(PassageAnchor(document: session.workspace.documents[index].id,
      page: result.hit.page, start: result.hit.start, length: result.hit.length, quote: "", rects: result.hit.rects))
    waitForFrames {
      reader.engine.mapRects([rect], page: result.hit.page) { mapped in
        guard let mapped = mapped.first else { preconditionFailure("Selection geometry must map") }
        let box = reader.canvas.rectForMatch(mapped)
        let point = reader.canvas.convert(CGPoint(x: box.midX, y: box.midY), to: nil)
        reader.onPassageChanged = { selection in
          guard let selection, !selection.text.isEmpty else { return }
          reader.onPassageChanged = nil
          precondition(selection.text.lowercased() == "dragon", "Double-click must select the complete word")
          done(selection)
        }
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
          let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: reader.presentationWindow!.windowNumber, context: nil, eventNumber: 0, clickCount: 2, pressure: 1)!
          if type == .mouseMoved { reader.canvas.mouseMoved(with: event) }
          else if type == .leftMouseDown { reader.canvas.mouseDown(with: event) }
          else { reader.canvas.mouseUp(with: event) }
        }
      }
    }
  }
  private func selectAndLink() {
    selectWord(in: 0) { [weak self] passage in
      guard let self else { return }
      try? session.readers[0].snapshot(to: output.deletingPathExtension().appendingPathExtension("selection.png"))
      session.beginLink()
      session.readers[0].presentationWindow?.contentView?.layoutSubtreeIfNeeded()
      try? session.readers[0].snapshot(to: output.deletingPathExtension().appendingPathExtension("linking.png"))
      selectWord(in: 1) { [weak self] _ in
        guard let self else { return }
        session.finishLink { [weak self] link in
          guard let self else { return }
          precondition(link.target != nil && link.source.document != link.target?.document)
          print("PASS native text selection and bidirectional passage connection")
          let reader = session.readers[0]
          session.activate(reader)
          session.navigate(to: link.target!) { [weak self] found in
            guard let self else { return }
            precondition(found && session.activeIndex == 1 && session.readers[1].currentPage == link.target!.page)
            session.goBack()
            waitForFrames { [weak self] in
              guard let self else { return }
              precondition(session.activeIndex == 0 && reader.currentPage == passage.page)
              print("PASS following a verified passage link and returning to the source position")
              verifyRevisedAnchor(link.target!) { [weak self] in self?.addFixtureNote(reader: reader, passage: passage) }
            }
          }
        }
      }
    }
  }
  private func addFixtureNote(reader: ReaderWindow, passage: TextPassage) {
          let anchor = reader.anchor(document: session.workspace.documents[0].id)
          session.recordNote(anchor: anchor, passage: passage, text: "Tandem annotation test", reader: reader, index: 0) { [weak self] mark in
            guard let self else { return }
            precondition(mark.pdfAnnotation)
            editFormAndExport()
          }
  }
  private func verifyRevisedAnchor(_ anchor: PassageAnchor, done: @escaping () -> Void) {
    let revised = session.readers[0].info!.url.deletingLastPathComponent().appendingPathComponent("Tandem B revised.pdf")
    let engine = PDFEngine()
    engine.open(revised) { result in
      guard case .success = result else { preconditionFailure("Revised fixture must open") }
      engine.locate(anchor) { found in
        precondition(found?.page == anchor.page + 1, "Quoted anchors must relocate after inserted pages and changed headers")
        engine.shutdown {
          print("PASS passage reanchoring after a revised PDF inserts a page and changes its header")
          done()
        }
      }
    }
  }
  private func editFormAndExport() {
    let reader = session.readers[0]
    reader.engine.mapRects([CGRect(x: 52, y: 535, width: 240, height: 26)], page: 0) { [weak self] rects in
      guard let self, let r = rects.first else { return }
      let box = reader.canvas.rectForMatch(r)
      let point = reader.canvas.convert(CGPoint(x: box.midX, y: box.midY), to: nil)
      for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
        let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
          windowNumber: reader.presentationWindow!.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        if type == .mouseMoved { reader.canvas.mouseMoved(with: e) }
        else if type == .leftMouseDown { reader.canvas.mouseDown(with: e) }
        else { reader.canvas.mouseUp(with: e) }
      }
      reader.engine.edit(.selectAll); reader.engine.insert("Tandem Form Test")
      let package = output.deletingPathExtension().appendingPathExtension("tandempdf")
      session.exportPackage(to: package) { [weak self] error in
        guard let self else { return }
        precondition(error == nil, "Portable export must succeed")
        precondition(reader.isDirty, "Export must not clear unsaved changes")
        reader.engine.save(to: output.deletingPathExtension().appendingPathExtension("saved.pdf")) { [weak self] error in
          guard let self else { return }
          precondition(error == nil)
          print("PASS exported PDF form/annotation snapshot preserves the live document's dirty state")
          cycle(0)
        }
      }
    }
  }
  private func cycle(_ step: Int) {
    guard step < 9 else {
      if full { searchHiddenPartner() } else { separateWindows() }
      return
    }
    let start = ProcessInfo.processInfo.systemUptime
    session.onFramesReady = { [weak self] in
      guard let self else { return }
      precondition(session.readers.filter { $0.canvas.image != nil }.count == 1)
      let pixels = session.readers.filter { $0.canvas.image != nil }.reduce(0) { $0 + $1.residentPixelCount }
      precondition(session.readers.filter { !$0.presentationVisible }.allSatisfy { $0.residentPageCount == 0 })
      precondition(pixels <= 24_000_000)
      switches.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
      cycle(step + 1)
    }
    session.collapse(step == 0 ? 1 - session.activeIndex : session.activeIndex)
  }
  private func searchHiddenPartner() {
    let source = session.activeIndex, target = 1 - source
    session.readers[source].search("dragon", scope: 1) { [weak self] in
      guard let self else { return }
      precondition(!session.searchResultRows.isEmpty && session.searchResultRows.allSatisfy { $0.document == target })
      waitForFrames {
        precondition(self.session.activeIndex == target)
        precondition(self.session.collapsed == nil)
        print("PASS search reveals the collapsed partner")
        self.session.readers.forEach { $0.hideSearch() }
        self.separateWindows()
      }
    }
  }
  private func separateWindows() {
    session.onFramesReady = { [weak self] in
      guard let self else { return }
      precondition(session.readers.allSatisfy { $0.window?.isVisible == true && $0.canvas.image != nil })
      print("PASS collapsing panes releases hidden bitmaps; separate windows render independently")
      restoreSplit()
    }
    session.applyLayout(.windows)
  }
  private func restoreSplit() {
    session.onFramesReady = { [weak self] in
      guard let self else { return }
      let pixels = session.readers.reduce(0) { $0 + $1.residentPixelCount }
      precondition(pixels <= 24_000_000)
      session.saveNow { [weak self] ok in
        guard let self else { return }; precondition(ok)
        let metrics: [String: Any] = ["pages": session.readers.map { $0.info?.pages ?? 0 }, "search_matches": matches,
          "switch_ms": switches, "max_main_thread_stall_ms": stall, "resident_bitmap_bytes": pixels * 4,
          "marks": session.workspace.marks.count]
        if full { heartbeat?.invalidate(); completion(metrics) }
        else {
          try? session.readers[0].snapshot(to: output)
          heartbeat?.invalidate()
          onIdle?()
          print("TANDEM_PHASE idle")
          reportTandemMemory("idle")
          DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self else { return }
            var remaining = 2
            for reader in session.readers {
              reader.setPresentationVisible(false)
              reader.engine.shutdown {
                remaining -= 1
                if remaining == 0 {
                  print("TANDEM_PHASE released")
                  reportTandemMemory("released")
                  DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [weak self] in
                    guard let self else { return }
                    heartbeat?.invalidate(); completion(metrics)
                  }
                }
              }
            }
          }
        }
      }
    }
    session.applyLayout(.split)
  }
}
