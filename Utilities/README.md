# Orbit Utilities

Optional companion tools for Orbit and the YQ Software Solutions suite. Derived from GPL-3.0-or-later source; exact origin and modification notices are in [UPSTREAM.md](UPSTREAM.md).

Open **My tools** from Orbit to manage your selection. Choose **By task** to add a group, **Quick find** (⌘K) to search, **All tools** to browse the catalogue or **Access** to review permissions. In **Menu bar**, reorder or hide tabs independently of whether their tools are enabled.

Build with `./build.sh`, test pure logic with `./build.sh --test`. The bundle is written under `build/stage/`. Run `build/OrbitUtilities --orbit-catalog` to export the feature catalog. Launch with `--orbit-tools` to open the feature chooser without enabling features. New installations start with no selected tools.

Permissions are optional and belong to this separate app identity. Enable only the tools you want. Background listeners and hardware services follow the feature availability controls. The companion's alternative Dynamic Island is optional; Orbit coordinates island visibility to avoid two overlapping panels.

Updates are delivered only through Orbit's signed bundle. Independent upstream update checks and downloads are disabled. Feedback opens the existing optional Orbit account suggestion flow. Hosted screenshot and recording links are unavailable until a separately reviewed YQ sharing service exists; local capture, recording and export remain available. No files are sent to the upstream maintainer.

Hardware, peripheral and third-party provider coverage is recorded separately in the parity report. Passing deterministic tests does not prove those integrations work on every Mac.

Set `YQ_STAGE_DIR` to an absolute alternate directory when building beside an open preview; packaging can select that bundle with `ORBIT_UTILITIES_APP`. Existing previews are retained while a fresh bundle is assembled.
