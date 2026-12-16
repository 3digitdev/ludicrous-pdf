# Project priorities

Performance, memory use, and CPU management are core product requirements. A slow or resource-heavy viewer defeats the purpose of Ludicrous PDF. Apply this priority to every feature and architectural decision.

- Keep UI work short. Rendering, PDF parsing, text search, and document JavaScript belong off the main thread.
- Bound bitmap sizes, caches, search results, and queued work. Cancel obsolete work and release resources when tabs become inactive or close. Never preload or render an entire document just because it has many pages.
- Avoid background polling and rendering when nothing changed. Document timers must be scheduled deliberately; track idle CPU and work done by inactive tabs.
- Preserve form data and document state when reclaiming resources.
- For changes affecting rendering, search, tabs, timers, or document lifetime, measure relevant latency, peak and steady memory, CPU, and resource release with representative large PDFs. Use the 642-page rulebook, 1,926-page stress document, and interactive form when available. Compare under the same conditions; do not substitute a fast workstation for an acceptable user experience.
- Report regressions and unmeasured areas plainly. Existing benchmark numbers are observations, not acceptable performance budgets. Resolve material regressions before calling the affected feature finished.

See docs/DEVELOPMENT.md for the current profiling command and known performance gaps.

# Verification scope

Run checks related to the changed behavior. Reserve the full suite for core-level changes and release preflight; do not repeat unrelated checks after small follow-up edits. Use focused performance checks when rendering, selection, or document lifetime changes.

For local macOS feature/UI iterations use `./dev.sh` (native architecture, incremental debug compilation and packaging). Use `./scripts/build-macos.sh --release` for optimized performance measurements and universal deliverables. Do not rebuild both release architectures after every small edit. Profiling scripts reject debug apps to keep comparisons valid.

# Highlight styling

Use the shared pastel orange in `macos/Sources/LudicrousPDF/AppColors.swift` for app-defined highlights, including future features. Reuse `AppColors.highlight` for normal highlights and `AppColors.activeHighlight` for the current match; use `AppColors.highlightColor` for a matching outline. Avoid introducing unrelated highlight colors or duplicating color literals. Preserve native system focus and accessibility behavior.

# Windows

Read [docs/WINDOWS.md](docs/WINDOWS.md) before Windows work. Use native Windows x64 and run `python windows/check.py` from the repository root. Keep platform-specific UI under `windows/` and share the C++ engine and PDF fixtures. Run both platforms' checks for shared engine changes. Distinguish headless engine results from interactive Windows validation. Mirror the colors above in native Windows drawing code.
