# Orbit 0.2.2 Beta 2 test report

**Build 10 · 14 December 2026 · Apple silicon · macOS 27.2.1**

## Player switching

On Beta 1, connecting Spotify, selecting Music and returning to Spotify brought back **Connect Spotify**. The source buttons unconditionally disconnected the active player.

On the installed Beta 2 build, the same sequence returned to Spotify with the playback controls and **Disconnect** available. The following checks used a running Spotify desktop app. They did not change playback or launch Apple Music.

| Action | Observed result |
| --- | --- |
| Spotify → Music → Spotify, twice | Spotify controls returned both times without reconnecting |
| Click Spotify while it’s selected | Controls remained available |
| Music tab → Focus → Music tab | Spotify stayed connected |
| Collapse and reopen Orbit | Returning to Music restored the controls |
| Disconnect Spotify, switch sources and return | Spotify stayed disconnected until explicitly reconnected |

## Automated coverage

All 53 tests in seven suites passed. The [player tests](../Tests/OrbitTests/PlayerTests.swift) use simulated player responses to check independent connections, commands, missing tracks, permission denial, a closed player and 100 rapid switches. The layout audit rendered 74 configurations. The release ZIP passed checksum and signature verification, and its extracted contents matched the installed build.

The live source-switch test used the unconnected Music view. Simultaneous playback from two real players was outside this check. Connections are in memory and end when Orbit quits.

## Upgrade notes

The ad hoc signature changed during the update. The existing macOS menu bar approval appeared enabled in System Settings while the installed app reported that access was missing. The saved icon placements remained intact. Follow the [approval refresh steps](../README.md#sync-with-macos) if needed. A consistent Developer ID signature is a priority before wider testing.

The [Beta 1 report](qa-0.2.2-beta.1.md) documents the earlier performance measurements and hardware coverage.
