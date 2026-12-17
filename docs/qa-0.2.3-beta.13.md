# Orbit 0.2.3 Beta 13 · Build 22

Tested 15 December 2026 on Apple silicon, macOS 27.2.1. Minimum supported macOS is 14.

## Interaction and visual checks

- Exercised the native panel with button clicks for custom duration, pause, resume, reset and switching between Focus and Break. Covered drawer hover, pointer crossings, click to close, interrupted animations, editor resizing, tool navigation and Awake cancellation on a simulated sleep event.
- Rendered 82 layouts, including the 25 tools and four new interval states. Compared the 78 shared captures with the previous baseline. The notch cap stayed visible through all 481 sampled frames.
- Warm debug tab layout and display requests took 9.85 ms at the median and 19.01 ms at p95 across 50 requests. These are local request timings, not frame rates.
- Confirmed macOS offered AirDrop for a local PNG. Rejected a remote URL without opening a picker.

## Licensing and delivery

- Two runs of Scripts/test.sh with device tests and local licence integration passed 91 tests each. Used a single simulated browser session across two purchases. Signing in afresh for every purchase exceeded the five-code hourly allowance. No production rate limits were changed.
- Exercised first activation, offline restoration, refusal on a second device, reinstall on the original Mac and permanent activation of the second simulated Mac after a separate purchase.
- Apple accepted submission c9b60508-13b4-4d95-8fdf-c75dea1b3859 with no issues. Verified the submitted archive hash, stapled ticket, Developer ID signature, Gatekeeper, distribution preflight and signed update feed.
- Upgraded a separate Build 21 app with Sparkle using a same-team test host and local account service. Verified Build 22 on disk, deep signature and Gatekeeper after installation. A locally ad hoc signed test host was rejected by the team-signed installer before this check.
- The website passed 76 tests, including feed and archive signatures, licensing and refund paths.

## Limits

No customer payment, email, physical AirDrop transfer or actual system sleep was triggered. Tests used one Mac and simulated the other device. These checks do not establish compatibility with every macOS release, display or third-party player.

Customer ZIP SHA-256 is `f4646d295e1d259792bf1d7f996cf893b187c2ad50d1d736e903c22ae7b5a627`.
