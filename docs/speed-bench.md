# The speed bench

`make bench` opens the fixture app's window and runs one turn of FlyHigh's loop 20 times
(`--runs`). It moves the real pointer and types real keys. `make bench ARGS='--help'` lists the
options. A stand-in model replies with a fixed script; its delays, `--first-token-ms` and
`--command-gap-ms`, are 0 by default, so the numbers are FlyHigh's own overhead.

All times are milliseconds on the uptime clock, printed per run and as p50, p95, min and max.
Percentiles are nearest-rank. Raw runs are written as JSON to `bench-results/` (not committed) or
to `--output`. Numbers depend on the Mac, the display's refresh rate and what else is running.

| Name | From → to | Real? |
|---|---|---|
| `move_to_frame_ms` | The pointer move was posted → the next frame arrived | Real. A frame arriving within a millisecond or two may not show the move yet |
| `frame_lead_ms` | The frame arrived → the time ScreenCaptureKit says the display shows it | Real |
| `capture_to_ready_ms` | The frame arrived → its JPEG still is ready to send to a model | Real |
| `first_token_ms` | The stand-in was asked → its first command | The stand-in's delay, not a model |
| `ready_to_start_ms` | The frame was ready → the first input was posted | Real overhead plus the stand-in's delay |
| `execution_ms` | The first input was posted → the fixture acknowledged the last | Real, plus the stand-in's gaps between commands |
| `click_to_ack_ms` | A click was posted → the fixture handled it | Real |
| `text_to_ack_ms` | The first key was posted → the fixture held the whole text | Real |
| `total_ms` | The frame arrived → the fixture acknowledged the last input | Real plus the stand-in's delays |

## The Hands bench

`make bench ARGS='hands'` runs every action line of the command grammar against the fixture app,
20 times, once nobody has touched the keyboard or pointer for 3 seconds. It also checks the order
of a reply, the named failures and that the pointer is back after every step. `--takeover` runs
with the Mac's pointer taken over, `--map-app NAME` times walks of a running app's live map, and
`--exercise NAME` presses cmd+N and cmd+W in that app and compares its map with a fresh walk.

Per kind of command, `ready_to_start_ms` runs from the line reaching Hands to the first input or
accessibility action, and `execution_ms` from there to the fixture reporting the effect.

## The capture bench

`make bench ARGS='--capture'` measures seeing alone. It moves the pointer and opens a small
window, and fails when a check on the pictures (masking, thumbnails, left-out windows, one-app
mode) does not hold.

| Name | What it is |
|---|---|
| `move_to_frame_ms` | The pointer move was posted → the next frame arrived |
| `capture_to_ready_ms` | Changing screen: the frame arrived → its JPEG still is ready |
| `capture_to_ready_still_ms` | Still screen: a still was asked for → it is ready. The picture made before is handed out again, so this is near zero |
| `jpeg_encode_ms`, `heic_encode_ms` | Encoding one frame, each format |
| `jpeg_bytes`, `heic_bytes` | The size of that still |
| frames a second | Frames that arrived while the pointer was kept moving for 3 seconds |
| still, whole display | Frames that arrived in 5 untouched seconds, and the processor time the bench used, as a share of one core. Other apps drawing make frames here |
| still, one app only | The same in one-app mode on the fixture's window |
| thumbnail | Asking for a small picture of a display → it is ready, and its size |
| `shareable_content_ms`, `start_capture_ms`, `stop_capture_ms` | How long ScreenCaptureKit took to answer each call of setting up a stream and stopping it, over as many streams as runs; and the first start of the process alone |

`flyhigh-bench stalls` starts and stops streams for up to 30 minutes (`--minutes`) and counts the
starts macOS does not answer within 5 s. It wears out the capture service of the Mac it runs on,
so it runs in the virtual Mac ([vm-checks.md](vm-checks.md)).

## The bar bench

`make vm-test ARGS='bar-bench'` times the command bar opening from Control+Space, in the virtual
Mac: the first opening after each of five starts, and 20 more after the first. Every span starts
when the bench posted the shortcut's first key.

| Name | → | Read |
|---|---|---|
| `press_to_hot_key_ms` | FlyHigh's shortcut handler ran | by FlyHigh |
| `press_to_window_key_ms` | the bar's window was key and in front, still transparent | by FlyHigh |
| `press_to_view_built_ms` | its view was built, or the kept one laid out | by FlyHigh |
| `press_to_shown_ms` | `show` returned; the opening motion's clock starts here | by FlyHigh |
| `press_to_takes_keys_ms` | the field had the keyboard and the main thread was free: a key typed now goes straight in | by FlyHigh |
| `press_to_first_frame_ms` | the first frame of the opening motion was on the display | by FlyHigh |
| `press_to_drawn_ms` | the motion's last frame was on the display: the bar fully drawn | by FlyHigh |
| `press_to_listed_ms` | the window server listed the bar | from outside |
| `press_to_opaque_ms` | the window server held it fully opaque | from outside |

FlyHigh notes its moments only while its setting `flyhigh.app.barTimingLog` names a file. The two
spans read from outside time any build:
`BAR_TIMING=external make vm-test ARGS='--app <FlyHigh.app> bar-bench'`.

## The other benches

| Bench | Where its numbers are defined |
|---|---|
| `make bench ARGS='loop'` | `Sources/Clocks/LoopSpan.swift` |
| `make bench-hearing` | `Sources/Clocks/HearingSpan.swift` |
| `make bench ARGS='live'` | `Sources/Clocks/LiveSpan.swift` |
| `make bench ARGS='safety'` | `verdict` and `promptRead` in `Sources/Clocks/Span.swift` |
| `make bench ARGS='model'` | `model_first_token_ms`, `model_first_command_ms` and `model_reply_ms`: the request was sent → the first text, the first whole command line, the end of the reply |
