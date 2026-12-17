# Using the new Orbit tools

**0.2.6 Beta 16 · Local build 27 · 18 December 2026**

Press **Control–Option–K**, type a tool name and press Return. Use the window button in the tool header to keep a tool open separately. To pin one, choose **… → Customize quick actions** in the bar. If all five spaces are taken, remove a shortcut first.

The five tools run locally. They never watch the clipboard or send text to a server. Use the standard paste shortcut to bring text in. Copy buttons put results on the system clipboard, where clipboard history may retain them. Drafts live in memory for the Orbit session. World clock preferences and the names and steps of saved recipes persist locally.

## World clocks

Use **Add city** to find an entry in the macOS time zone list. Pin up to 12 additional zones. Enter a local date and time or drag the slider. Check the date and UTC offset in each row before you copy the times. **Now** resumes the live clock. Sun and moon symbols indicate 7 am to 7 pm and the remaining hours, respectively.

![World clocks](screenshots/tools27/world.png)

## Math pad

Try these four lines.

```
monthly = 12.50
annual = monthly * 12
annual - 15%
2.5 km to mi
```

Click a result to copy it. Reference a previous number with `ans`, a variable name or a physical line number such as `line2`. Use `#` to start a comment. Direct percentage additions and subtractions apply to the running amount. Use `10% of 200` to calculate a portion. A conversion suffix applies to the expression on its left. References use the numeric result without the unit.

Supported conversions include mm, cm, m, km, in, ft, yd, mi, g, kg, lb, oz, ms, s, min, h, day, ml and l within their respective families. The pad supports up to 100 lines, 512 bytes per expression and 8 KiB per draft. It has no currency feed, arbitrary scripting or general natural-language parser.

![Math pad](screenshots/tools27/math.png)

## Text cleanup

Paste a list on the left. Add a step, then click its name to move or remove it. Order matters. For example, converting to lowercase before removing duplicates merges entries with different capitalisation. Preview the result on the right and choose **Use result** to make it the next input. Save up to 20 named recipes of up to 12 steps. The limit is 64 KiB and 5,000 input lines. Processing normalises line endings to LF.

![Text cleanup](screenshots/tools27/cleanup.png)

## Dev tools

Choose a conversion explicitly or let Auto detect suggest one from the text you supply. JSON formatting keeps the original number tokens, duplicate keys, escapes and order. Select Unix seconds or 13-digit milliseconds, ISO 8601 timestamps, UTF-8 Base64, URL components, SHA-256 or SHA-512. Generate up to 100 version 4 UUIDs at a time. The input limit is 64 KiB. JSON formatting allows up to 64 levels of nesting and 256 KiB of output.

![Dev tools](screenshots/tools27/developer.png)

## Compare text

Paste an original and a revision. Choose **Compare** to see old and new line numbers, additions and removals. Paired lines underline the span between the common prefix and suffix. Enable **Changes only** to hide unchanged lines. **Copy diff** copies the full line comparison for sharing. It is a readable summary, unsuitable for applying as a Git patch. Each input supports up to 500 lines and 32 KiB. Differences in line ending style are ignored.

![Compare text](screenshots/tools27/compare.png)

## Research and scope

These are independent implementations of selected workflows. No vendor binaries, code, media or artwork are bundled.

| Product reviewed | Source and observed workflow | Scope in this build |
| --- | --- | --- |
| Dato | [World clocks and time travel](https://sindresorhus.com/dato) | Local time planning and saved zones, without calendar integration or meeting alerts |
| Soulver | [Mac overview](https://soulver.app/) and [phone demo](https://soulver.app/screens/soulver-iphone-demo.mp4) around 0:04 and 0:26 | Live calculation results, named amounts, percentages and selected unit conversions |
| Text Workflow | [Mac feature list](https://apps.apple.com/us/app/text-workflow-clean-your-text/id1600520682?mt=12) | Ordered, reusable local recipes with 15 operations, without scripting or cloud sync |
| DevUtils | [Tool list](https://devutils.com/), [timestamp detection](https://devutils.com/assets/features/feature-smart-dark.mp4) around 0:04 and [batch generation](https://devutils.com/assets/features/feature-generate-dark.mp4) around 0:04 | Selected offline transformations and UUIDs from explicit input |
| Kaleidoscope | [Text Compare](https://kaleidoscope.app/) | Text revisions only. File, folder, image and Git merge workflows are outside this build. |

## Verification

- Ran `ORBIT_DEVICE_TESTS=1 bash Scripts/test.sh`. Swift Testing reported 124 tests across 18 suites and marked the legacy browser purchase scenario skipped. The 18 new tests cover tool search and pins, DST gaps and repeats, UTC aliases, fractional offsets, dates across years, exact byte changes, parser limits, recipe ordering, conversions, invalid input and reconstructing both inputs for 100 comparison pairs.
- Ran the debug app with `--smoke-test`. AppKit entered text into each new editor, applied a cleanup preview, compared revisions, changed the world time slider and checked draft retention. Existing Focus, drawer, hover, Shelf, panel and simulated sleep checks also passed.
- Ran `--audit-ui` and rendered 135 layouts. Inspected the new compact examples above. The UI fixtures use sample text. The separate `--audit-notch` run before final menu and comparison refinements sampled 570 frames with no missing camera cap.
- The UI tests cover representative paths. Every menu item, clipboard destination, locale and older macOS release has not been exercised. No new audio permissions or external services are needed.

## Installed build

Verified the Developer ID signature and nested components, backed up build 26, then installed and launched build 27 locally. The new native executable matched the packaged candidate. The audio companion executable matched build 26 byte for byte. The original quick action IDs and display preference were preserved. No new permissions were granted. This local build has no new notarisation ticket or public release.

Opened the installed app using Control–Option–K. Confirmed all five entries. Math pad evaluated 75 plus 10% and then divided the answer by three to give 27.5. Dev tools recognised and formatted a JSON object. Text cleanup reduced a padded list with a blank line and a duplicate to two distinct entries. Compare text showed one addition and one removal for a single-digit change and hid the unchanged line on request. Moving the slider to noon in Sydney on 18 December showed 8 pm on 17 December in New York. Returned to live time and cleared sample inputs.
