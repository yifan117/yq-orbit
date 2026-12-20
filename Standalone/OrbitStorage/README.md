# Orbit Storage

A standalone, read-only folder explorer for Apple silicon Macs running macOS 14 or later. Choose a folder with ⌘O. Compare sizes in the segmented bar and ranked list, click Explore to open a subfolder, use ⌘[ to go back and ⌘R to rescan the original selection. Click the magnifying glass to reveal a local item in Finder. Escape cancels active work and retains the previous result.

## Local build and checks

Use an Apple silicon Mac with Swift 6 and the Apple command line tools. Run from the project directory.

```sh
bash Scripts/build.sh
bash Scripts/qa.sh
```

The build script produces `build/Orbit Storage.app` and a local test archive at `build/Storage-local.zip`. Both use ad hoc signing. Rebuilding replaces these generated outputs. No external Swift packages, production credentials or installation are needed. On synced drives, Finder metadata may be attached after copying. Use the archive extracted to an unsynced location for strict signature checks.

QA runs the `StorageChecks` unit executable, rebuilds the app, verifies the identifier, minimum OS, arm64 executable, licence and ad hoc signature, then extracts and strictly verifies a clean copy. A separately signed copy runs a headless entry point with the app's explorer model and compiled release scanner objects. It uses a temporary home and synthetic directories. The distributed app target excludes all test code.

For optional volume checks, set `ORBIT_QA_TEAM_ID` to the expected Apple team ID and run `bash Scripts/volume-qa.sh` with one or more absolute paths to existing local fixture DMGs. Each needs a timestamped Developer ID Application signature from that team. The script creates no images. It mounts each read-only, tests the mount boundary, checks direct selection and simulates access failures using temporary child-process sandbox rules. It ejects each fixture after testing. Use only dedicated single-volume fixtures whose `Chosen` folder contains exactly these regular files.

| Path inside the fixture | Bytes |
| --- | ---: |
| `Chosen/Hidden.app/Contents/file` | 10 |
| `Chosen/Résumé/File` | 7 |
| `Chosen/.hidden` | 3 |

Before distribution, check the native picker, keyboard and mouse navigation, cancellation, light and dark appearance, VoiceOver and the visible Finder selection in a disposable account on macOS 14 and a current system. Check permission prompts, actual offline provider folders and removable volumes separately. This build does not include a distribution signature or notarisation.

## Counting rules

- The default **File size** adds regular file lengths. **On disk** uses reported 512-byte blocks. Both omit directory metadata. Sparse files, compression, APFS clones and shared blocks can produce different figures. Neither figure predicts recoverable space.
- The chart shows up to six individual segments. Remaining bytes share a grey segment. Zero-byte entries stay in the list. Hover to inspect segment names or exact row byte counts.
- The scanner walks hidden folders and packages. It skips symbolic links and special files, stays on the starting device and charges a hard-linked file once, to the first path in depth-first, bytewise filename order.
- A partial result includes only counted bytes. Unreadable entries, invalid filenames, other devices, recognised cloud placeholders, changed directory identities, overflow or safety limits mark affected branches. Limits are one million items including the root and 192 directory levels including the root. At the item limit, only a subset of directory entries is available.
- The scanner reads directory listings and metadata without reading file contents. Scans and Finder path checks temporarily disable automatic downloads of dataless files on their own thread. They skip dataless flags and legacy hidden names ending in `.icloud`. A provider may refresh metadata and an ordinary file with a placeholder-style name may be skipped. Finder handles any subsequent preview independently.
- Results live in memory and can become stale during or after a scan. Rescanning checks the root identity. Finder reveal checks identities along the path. Paths containing symbolic links must be selected directly at their physical location. Cancellation is cooperative between filesystem operations, so a stalled volume may delay the worker's exit.

## Origin and licence

The scanner, aggregation, layout, interaction code, test fixtures and icon drawing were written for this standalone project. The segmented bar and compact list follow the YQ design brief. The orange drive and split dial in `Scripts/Icon.swift` use original geometry rendered with Core Graphics and Image I/O. SwiftUI and AppKit provide native controls and system symbols. Apple frameworks are supplied by macOS. No third-party source, artwork, fonts or libraries are bundled.

Orbit Storage is free software under the GNU General Public License, version 3 or any later version, without warranty. See [LICENSE](LICENSE) for the unmodified GNU GPL version 3 text. Include the corresponding source, build scripts and licence with any distributed build.
