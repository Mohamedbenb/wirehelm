# Pixel notification drawer update cadence

Measured on a Pixel 10 running CP4A.261105.040.A1, over Remote ADB on 26 November 2026. Android rendered the drawer. Wirehelm's production glass targets are the Edge panel and its handle. No build, hook installation, SystemUI restart or material change was part of this investigation.

## What was counted

For each interval, subtract the cumulative frame count for the named window in `dumpsys gfxinfo com.android.systemui framestats`. For cadence, compare newly observed, unflagged IntendedVsync timestamps between snapshots. These measure frames rendered by a window and their intended timing. The physical panel can continue scanning out an unchanged buffer. The bounded timestamp history can contain fewer frames than the cumulative counter, and snapshots can straddle frame completion. Do not use the process-wide total to estimate shade activity.

Window | Condition | Observation
--- | --- | ---
NotificationShade | Closed for 6.92 s | 0 frames
NotificationShade | Open notifications twice | 66 and 65 frames, dominant spacing 8.3 ms
NotificationShade | Settled, two samples | 0 frames in 11.09 s and 0 in 6.83 s
NotificationShade | Notifications to expanded QS | 88 frames, dominant spacing 8.3 ms
NotificationShade | Settled expanded QS for 10.95 s | 0 frames
NotificationShade | Collapse QS / collapse notifications | 57 / 55 frames, dominant spacing 8.3 ms
StatusBar | Same two settled notification intervals | 12 and 7 frames, usually about 1 s apart
Wirehelm Edge panel | All the above intervals | 0 new frames

Transition windows included command overhead and a settling period. The roughly 120 Hz figure describes the active burst. It is derived from adjacent timestamps, not the count divided by the entire observation window.

A separate hands-off run kept the Pixel awake and sampled from 22:29:44 through 22:30:53. Consecutive roughly ten-second bins had **181, 2, 0, 0, 1, 0, 0** shade frames and **10, 12, 10, 11, 10, 11, 10** status-bar frames. This matters for idle budgeting: no user gesture does not guarantee no system activity. The first burst was not attributed to a specific event. The minute boundary fell in the two-frame bin; we did not trace which view caused those frames.

## Components and triggers

- **Scene, scrim and header.** The phone exposes a Compose scene root, a shade header and a shared notification container. Across a separate seven-second open/QS/close trace, SystemUI emitted 323 Choreographer frame markers, 223 Compose:recompose markers, 15 measure markers, 15 layout markers and two NotificationStackScrollLayout#onMeasure markers. These are process-wide named sections. Nested sections can overlap. They establish that scene work was frequent while stack measurement was infrequent. They cannot identify how many times any particular tile, label or card repainted. Upstream scrim code schedules or animates changes to dimming as shade state changes. [AOSP scrim controller](https://android.googlesource.com/platform/frameworks/base/+/66c7ea91b413c9d812047288efb343c16b23d865/packages/SystemUI/src/com/android/systemui/statusbar/phone/ScrimController.java)
- **Stack and notification backgrounds.** The live hierarchy exposed one stack scroller, seven expandable rows, two child containers, seven dimmed background IDs and three normal background IDs. These are accessible hierarchy occurrences, not a count of independently composited layers. Upstream stack code combines pending updates at pre-draw, calculates child positions and applies or animates the resulting states. An animation can reposition or clip existing content across many frames. [AOSP stack pre-draw](https://android.googlesource.com/platform/frameworks/base/+/26e492cc4b1ac3dd9fcea6e51c78373864fe2cb7/packages/SystemUI/src/com/android/systemui/statusbar/notification/stack/NotificationStackScrollLayout.java)
- **Content and actions.** A controlled shell notification produced 138 shade frames on insertion, three on a same-key text change and 60 on targeted removal in a separate run with the drawer visibly open. Two taps on the test row's expand button produced 123 and 140 frames. These are whole-window responses, including animations and any coincident work. No per-row repaint or bind count is inferred. Android's bind pipeline invalidates an individual entry and coalesces requests. Expansion can change row height, neighboring row positions and clipping while a text update can leave them alone. [AOSP notification bind pipeline](https://android.googlesource.com/platform/frameworks/base/+/master/packages/SystemUI/src/com/android/systemui/statusbar/notification/row/NotifBindPipeline.java)
- **Dragging.** A 380 ms upward gesture produced 84 shade frames with mostly 8.3 ms spacing; the next hierarchy had zero visible notification rows. A slower 120 px drag inside the test card produced 149 frames, retained eight rows and returned the test card to its original bounds. These establish gesture or settling work. Neither establishes sustained scrolling of a long list. No personal notifications were opened or dismissed.
- **Quick Settings and brightness.** The compact shade exposed four large tiles. Expanded QS exposed four large and eight small tiles, twelve tile icon IDs, one brightness slider, a footer and media controls. Changes in scene geometry, tile state and slider progress are separate inputs. No tile was toggled and system brightness was not changed. No individual tile paint frequency or slider input latency was measured.
- **Clock, status and media.** The expanded header has its own clock and battery view. The separate status-bar window's approximately one-second cadence is compatible with Wirehelm's configurable network-speed timer; this run did not isolate the timer. Media controls were present; no active playback benchmark was run. A reference AOSP seek-bar implementation samples playing position every 100 ms under its listening conditions. This is a source example, not a measured rate for the Pixel's player. [AOSP media seek bar](https://android.googlesource.com/platform/frameworks/base/+/37259089a220aeb67a76af2aa60e732e0e623363/packages/SystemUI/src/com/android/systemui/media/SeekBarViewModel.kt)

## Consequences for a glass prototype

Start with one notification background and leave the native foreground and input handling in place. Track row identity, bounds, clip, radius and opacity separately from changes to text, icons and actions. Update the glass geometry from the same frame as native motion. Coalesce duplicate state and stop scheduling frames once settled. If the backdrop itself moves behind a stationary card, test whether the compositor updates it independently before choosing any capture cadence.

The standalone engine already has a bounded pose/appearance join with size and generation checks in GlassNativeFrameState. The Edge CardCompositorBroker coalesces pending state and compares uniforms; an apply still submits geometry and visibility transactions. Its 64 ms throttle updates the optional text sampling region. Using that throttle for card motion would skip most positions in the measured transition. The existing broker assumes an owned surface parent. A notification row ID gives us a View, not proof of a suitable surface per card. Confirm ownership, clipping, group boundaries and Z order before sharing or allocating compositor layers.

Use the stock runs as the control for any later opt-in experiment. Measure idle submissions, transition frame deadlines and GPU cost, position/clip agreement during motion, and resource release after collapse. The key missing cases are sustained scrolling with enough content, group expansion, active media or progress notifications, lock-screen redaction and a moving backdrop. A per-element draw counter or frame-correlated property probe would be needed to assign update rates to individual surfaces. Historical Glass Lab measurements cover the standalone preview and cannot substitute for those measurements in SystemUI.

Test notifications were cancelled by their exact shell tag, the temporary device helper was removed and the shade was collapsed after testing.

## Brightness, QS paging and tile editor follow-up

Measured on the same build using per-window gfxinfo deltas. Gestures targeted the slider, pager and edit button located in the current accessibility hierarchy. Each active sample includes input, animation, a settling interval and collection overhead. Median adjacent intended vsync gaps during all measured interactions were 8.33–8.34 ms. Retained timestamp history is bounded; frame totals use cumulative counter differences.

| Action or state | Shade frames | Observation window |
| --- | ---: | ---: |
| Drag brightness for 850 ms | 160 | 2.19 s |
| Drag brightness back for 850 ms | 163 | 2.10 s |
| Page left in expanded QS | 107 | 1.66 s |
| Leave second QS page still | 1 | 5.12 s |
| Page right to original tiles | 80 | 1.78 s |
| Enter tile editor | 119 | 1.22 s |
| Scroll down in editor | 171 | 1.44 s |
| Leave scrolled editor still | 626 | 5.24 s |
| Scroll up in editor | 176 | 1.50 s |
| Exit editor | 76 | 1.29 s |
| Reopen editor, leave initial viewport untouched | 731 | 6.10 s |
| Same viewport, later untouched interval | 858 | 7.18 s |
| Return to normal QS and leave still | 0 | 6.29 s |

The slider value went from 16.6% to 47.7% during the first manual-mode drag. We temporarily disabled adaptive brightness for the drag and reapplied the recorded brightness before restoring automatic mode. Final mode (1) and stored system brightness (3) matched the initial readings. Under automatic control the live float subsequently differed from its initial reading. The tile layout setting matched before and after. The second QS page showed different tile content, returning restored the original content, and scrolling the editor changed the visible entries. No tile was rearranged. The drawer was collapsed after both runs.

The editor's roughly 120 rendered frames/s persisted on both the unscrolled and scrolled viewport. In the repeat run, three in-memory screenshots of the first editor viewport were compared to the first sample. Neither comparison had a pixel exceeding a five-level luminance-difference threshold across the header and editor (display rows 0–2359). This excludes the bottom navigation strip, may miss subtle or between-sample changes, and does not identify the component scheduling frames. Screenshots were not retained. The observed frame cadence is for the shade window; it does not prove the tiles were rebound or the display physically changed each frame.

For a glass prototype, drive slider fill/thumb geometry from brightness input and follow page transforms during paging. Treat the editor as its own state. Registering a new glass transaction on every shade draw would produce about 120 submissions/s in the untouched editor on this configuration, even when sampled visible content is stable. Compare material state before submitting, and track genuinely changing backdrop inputs separately. Drag-to-reorder, individual tile toggles and active media were outside this run.

## Does horizontal QS paging redraw the brightness bar?

On the stock Pixel renderer, compared the full 996 × 137 slider rectangle with a pre-swipe capture at four held offsets (90, 270, 510 and 730 px) in each direction, then at rest on each destination page. All ten slider crops were RGB-identical to the initial crop. For the same eight intermediate samples, 312,195–482,337 pixels in the tile pager differed from the initial page by more than five luminance levels. The destination tile contents changed and the return gesture restored the original page. The sampled slider bounds and initial/final display brightness matched. Captures were processed in memory. Held-position samples are not exhaustive captures of every transition frame.

In a separate five-second trace with two uninterrupted 700 ms swipes, the SystemUI process emitted 263 Choreographer frame markers, 66 begin sections with “pager” in the name, six Compose:recompose, six measure and six layout markers, and zero begin sections named for brightness. The trace does not instrument every drawing lambda. Zero named brightness markers cannot establish zero slider draw callbacks or stable draw-owner identity.

The AOSP reference layout supplies BrightnessSliderContainer and TileGrid as distinct slots with separate view models. Compose graphics layers may replay drawing commands without re-running application drawing code. These explain how window activity can coexist with identical slider pixels; neither identifies the exact path taken by this Pixel binary. [QS layout source](https://android.googlesource.com/platform/frameworks/base/+/9b4fcde939472adb8816e202f4a7b97c639492bc/packages/SystemUI/src/com/android/systemui/qs/composefragment/QSFragmentCompose.kt#702) · [Android graphics layer documentation](https://developer.android.com/develop/ui/compose/graphics/draw/modifiers)

For the historical flash, distinguish two retained engine paths. GlassBrightnessMaterial.draw returns false on an unavailable backend, so a caller honoring its contract retains stock drawing. GlassNativeFrameMaterial.record gates stock replacement on readiness; close retires a surface and explicitly accounts for Compose replacing a draw owner. A transient fallback or a gap between owners is a testable hypothesis. Neither the historical integration path nor a material handoff occurred in the stock experiment. To attribute a flash, correlate component draw/owner identity, stock-replacement decision and surface visibility/commit with the visible frame in a glass-enabled reproduction.
