# Ludicrous PDF

A fast, open-source PDF viewer for macOS. Built with Swift, AppKit, and PDFium, with support for embedded JavaScript and fillable forms.

## Install

[Download the latest Mac release](https://github.com/3digitdev/ludicrous-pdf/releases/latest), open the DMG, and drag **Ludicrous PDF** into **Applications**.

Requires macOS 13 or later. Apple Silicon and Intel are included. This early release is locally signed, not Apple-notarized; macOS may require [first-launch approval](https://support.apple.com/en-us/102445).

Windows and Linux versions are planned; they are not available yet.

## Features

- Forms, JavaScript calculations, and saving edited copies.
- Document tabs, drag-and-drop opening, and recent files.
- Contents tree and local bookmarks with rename support.
- Search with context previews and Match Case.
- Zoom, page fitting, and rotation.
- Light/dark appearance and interface font settings (**⌘,**).
- Update checks at launch and hourly. Installation is your choice.

Try the [interactive character sheet](samples/wayfarer-character-sheet.pdf) for autofill, calculations, and collapsible sections.

The viewer currently displays one page at a time. Some Acrobat-specific JavaScript APIs, printing, and general text selection are not implemented.

## Build

Install Apple's Command Line Tools, then run:

```sh
./scripts/build-macos.sh
open 'dist/Ludicrous PDF.app'
```

The first build downloads the pinned PDFium and Sparkle dependencies. No Electron or browser runtime is used.

## Publish a release

After committing changes and editing `RELEASE-NOTES.md`:

```sh
./publish.sh 0.1.1
```

This verifies the app, builds a universal DMG and update ZIP, signs the update with your Keychain key, and publishes the release and update feed. See [development notes](docs/DEVELOPMENT.md) for setup, tests, and current limits.

MIT licensed. PDFium, V8, and Sparkle retain their own licenses, included in the app.
