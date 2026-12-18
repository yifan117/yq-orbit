# Orbit Utilities

Optional companion tools for Orbit and the YQ Software Solutions suite. Derived from GPL-3.0-or-later source; exact origin and modification notices are in [UPSTREAM.md](UPSTREAM.md).

From the notch, choose **Tools → All tools → Orbit Utilities → Open My tools**. Start with the tools you use most. A fresh installation has no tools selected.

<p align="center">
  <img src="../docs/screenshots/utilities-menu.png" width="37%" alt="Orbit Utilities menu with Stay awake and Toolbox tabs">
  <img src="../docs/screenshots/my-tools.png" width="59%" alt="My tools showing four selected tools and suggestions for more">
</p>

## Find a tool

Choose **By task** to see tools for a particular job. For example, the Video calls collection groups App volume, Mic shortcut, Camera check and Switch speakers. Press **⌘K** for **Quick find** or browse **All tools**. Open **Access** to review permissions.

<p align="center">
  <img src="../docs/screenshots/by-task.png" width="48%" alt="Video calls collection with four tools and an option to add the three remaining tools">
  <img src="../docs/screenshots/quick-find.png" width="48%" alt="Quick find showing Snap windows and its Accessibility requirement">
</p>

## Arrange the menu

In **Menu bar**, drag a tab to change its position or turn it off to hide it. Hiding a tab keeps its tools enabled. The preview shows the arrangement before you open the menu.

<p align="center">
  <img src="../docs/screenshots/menu-bar.png" width="620" alt="Orbit Utilities settings with a live menu preview, tab order and menu bar icon choices">
</p>

## Build and test

Build with `./build.sh`, test pure logic with `./build.sh --test`. The bundle is written under `build/stage/`. Run `build/OrbitUtilities --orbit-catalog` to export the feature catalog. Launch with `--orbit-tools` to open the feature chooser without enabling features.

Permissions are optional and belong to this separate app identity. Enable only the tools you want. Background listeners and hardware services follow the feature availability controls. The companion's alternative Dynamic Island is optional; Orbit coordinates island visibility to avoid two overlapping panels.

Updates are delivered only through Orbit's signed bundle. Independent upstream update checks and downloads are disabled. Feedback opens the existing optional Orbit account suggestion flow. Hosted screenshot and recording links are unavailable until a separately reviewed YQ sharing service exists; local capture, recording and export remain available. No files are sent to the upstream maintainer.

Hardware, peripheral and third-party provider coverage is recorded separately in the parity report. Passing deterministic tests does not prove those integrations work on every Mac.

Set `YQ_STAGE_DIR` to an absolute alternate directory when building beside an open preview; packaging can select that bundle with `ORBIT_UTILITIES_APP`. Existing previews are retained while a fresh bundle is assembled.
