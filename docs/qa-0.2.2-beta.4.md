# Orbit 0.2.2 Beta 4 verification

14 December 2026 · Apple silicon · macOS 27.2.1

## Awake

- All 60 Swift tests passed. New cases cover 12 display toggle cycles, preference persistence, recovery from a missing power assertion, stop and deadline handling. Tests queried the operating system for the current assertion level.
- A separate probe used the same power assertion code with a nine-second deadline. The Mac’s idle sleep assertion retained its original ID through two display-on cycles. The display assertion disappeared between cycles. After the original deadline macOS reported neither assertion, even without Orbit’s UI timer.
- The installed private beta held both power assertions during an indefinite session on battery. Power settings and lock policy were unchanged.
- The app smoke test exercised the display change and sleep handlers, including a display event after suspension. Both assertions were released and stayed off. No actual sleep, shutdown, update or lid closure was forced during testing.

## Interface

The debug audit rendered 78 layouts. In one run of 50 warm tab layout and display requests, the median was 8.2 ms and the 95th percentile was 18.3 ms. Reviewed the timer, indefinite sessions, display switch positions and compact view. The panel, drawer, tab and interrupted animation smoke tests passed.

## Coverage limits

A power assertion prevents idle sleep. It cannot override critical battery conditions, lid sleep, manual sleep or system shutdown. Display-on mode does not override authentication or screen locking. Confirm overnight behaviour and external displays on additional Macs before general release.
