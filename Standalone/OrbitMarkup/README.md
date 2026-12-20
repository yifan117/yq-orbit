# Orbit Markup

A single-window screenshot editor for Apple silicon Macs running macOS 14 or later. Open a single-frame PNG, JPEG or TIFF with **Open image** (⌘O). The original stays on disk and edits live in memory.

## Annotate

- Choose Highlight, Outline or Redact and drag a rectangle. Each completed mark switches back to Select. Drag inside a mark to move it or drag a corner to resize it. Arrow keys move by one pixel, or ten with Shift.
- Press Escape to cancel a drag. Use Delete, Undo (⌘Z) or Redo (⇧⌘Z). The last 100 changes can be undone.
- Use Fit (⌘0), zoom out (⌘−), zoom in (⌘=) or click the percentage for 100%. Scroll to reach the image edges.
- Choose **Export copy** (⌘S) and enter an unused PNG filename. Choose a new name for every subsequent copy. Closing the editor discards the editable marks.

Only Redact covers pixels with opaque black. Cover the entire sensitive detail, including any shadows or borders. Check the exported copy before sharing. The editor does not search for sensitive information or remove it from your original, the filename or other files.

## Files

Input is limited to 50 megapixels and 32,768 pixels per side. The editor applies orientation, converts to 8-bit sRGB and preserves transparency outside marked areas. Display zoom and source DPI do not rescale the output. Wide-gamut and high-bit-depth images may change colour. Export paints the source and marks onto a fresh bitmap, draws redactions last, then keeps only pixel, palette and colour information in the PNG. The copy contains no original metadata, editable layers or source thumbnail.

Saving uses a private staging directory alongside the destination and an exclusive rename. Choose a local writable folder whose filesystem supports this operation. The app sends no data over the network. macOS may sync files you choose in cloud-backed folders.

## Local development

Use an Apple silicon Mac with Swift 5.10 or newer and the matching macOS Command Line Tools. From the project root run

```sh
Scripts/test
Scripts/package
Scripts/smoke
```

The independent Swift test runner uses generated fixtures and native canvas events. No XCTest installation is required. The package script builds with two jobs, renders the app icon, embeds the licence and signs the local bundle ad hoc. Its output is `build/Orbit Markup.app`. Move any previous build aside first. For a restricted build host that cannot start a nested SwiftPM sandbox, use `Scripts/package --disable-sandbox` with this dependency-free package.

The smoke script checks the signature, creates a temporary local archive and verifies a restored copy including the packaged executable’s `--version` output. File providers may add Finder information to bundles in synced directories. Use a clean local folder outside sync for strict verification. Production signing, notarisation and distribution are separate.

## Licence and provenance

Copyright YQ Software Solutions. The original editor, tests, build scripts and icon are licensed under GNU GPL version 3 or later, without warranty. See [LICENSE](LICENSE) and [PROVENANCE.md](PROVENANCE.md).
