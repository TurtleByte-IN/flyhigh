# The vendors' live services, and which can drive FlyHigh

Read on 17 December 2026 from each vendor's own pages, for the always-listening engine
(FLY-20). It replaces what sections 3.3 and 3.4 of `skydive-study.md` say where the two differ.

## The plain answer

FlyHigh's command grammar is text, one command per line, carried out as each line arrives. A
live service can drive it if it hears audio, takes pictures of the screen, takes text (the live
map, the clock, what ran), and gives its answer in a form that holds command lines.

| Service | Can it drive the grammar? | How | Built |
|---|---|---|---|
| OpenAI GPT-Realtime-2.1 | Yes, fully | It can answer in text instead of speech, streamed, so lines run as they arrive | Yes, checked against the service; offered first |
| OpenAI GPT-Realtime-2.1 mini | The API allows it; the model does not manage | The same API, but it did not keep to the grammar | Works as a setting, not offered |
| Google Gemini Live 1 | Yes, with limits | It can only speak, so the lines come as the argument of one function call, whole. It writes coordinates on a scale of 0 to 1000 | Yes, checked against the service; offered, labelled Experimental |
| OpenAI GPT-Live-1.1 | No | It takes no picture and hands every task to a second model | No |
| Google Gemini Live Duplex 1 | No | It takes no text during a session, and Google says not to leave it on | No |

## OpenAI GPT-Realtime-2.1 and GPT-Realtime-2.1 mini

| Item | Value | Source |
|---|---|---|
| Transport | WebSocket `wss://api.openai.com/v1/realtime?model=…` with `Authorization: Bearer`; also WebRTC and SIP | https://developers.openai.com/api/docs/guides/voice-websockets?api=realtime |
| Audio in | PCM 16-bit mono at 24 kHz ("Always `24000`"), or G.711 at 8 kHz; base64 in `input_audio_buffer.append`, at most 15 MiB a message | https://developers.openai.com/api/reference/resources/realtime/client-events |
| Pictures in | An `input_image` part of a user message, as a data URL, with `detail` `auto`, `low` or `high`. No video and no stated rate: each picture is one item of the conversation. No stated size either; measured, `high` keeps a picture whose short side is at most 512 pixels and shrinks a larger one to that (`AGENTS.md`, "What we learnt") | https://developers.openai.com/api/docs/guides/realtime-conversations, "Image inputs"; client-events reference |
| Text in | `conversation.item.create` with `input_text`; it asks for no reply by itself | same, "Text inputs and outputs" |
| Output | `output_modalities` is `["audio"]` or `["text"]`, not both. Text streams as `response.output_text.delta` | same; client-events reference |
| Does it write while listening? | No. A reply starts when a turn ends | same |
| How a turn ends | `server_vad` (silence, 500 ms by default), `semantic_vad`, or `turn_detection: null`, where the client sends `input_audio_buffer.commit` and `response.create` | https://developers.openai.com/api/docs/guides/realtime-vad |
| Interruption | With VAD on, speech cancels the running reply by itself (`interrupt_response`); otherwise `response.cancel` | realtime-conversations, "Interruption and Truncation" |
| Session length | 60 minutes at most. Nothing is kept afterwards: a new connection is an empty session | realtime-conversations, "Session lifecycle events" |
| Keep-alive | None is asked for | the pages name none |
| Limits | 128,000 tokens of context, 4,096 output tokens a reply at most; 400 requests and 200,000 tokens a minute on the first paid tier | https://developers.openai.com/api/docs/models/gpt-realtime-2.1 |
| Price, per 1M tokens | 2.1: text $4 in, $24 out; audio $32 in; image $5 in; cached $0.40 (image $0.50). mini: text $0.60 in, $2.40 out; audio $10 in; image $0.80 in; cached $0.06 text, $0.30 audio, $0.08 image | https://developers.openai.com/api/docs/pricing, "GPT-Realtime" |
| How audio is counted | "1 token per 100 ms" of the user's audio; silence that VAD filters out is not counted; the whole conversation is read again for every reply | https://developers.openai.com/api/docs/guides/voice-latency-cost?api=realtime |

- **Fast mode:** the Realtime session has no service tier field. Nothing to set.
- **What FlyHigh does with it:** asks for text, sends Hearing's 16 kHz audio resampled to 24 kHz,
  keeps the newest frames and the newest state in the conversation and deletes the older ones,
  and after a reconnect tells the empty session what happened so far.

## Google Gemini Live 1

| Item | Value | Source |
|---|---|---|
| Transport | WebSocket `wss://generativelanguage.googleapis.com/v1beta/interactions/live` with `x-goog-api-key`; also WebRTC, and the older `BidiGenerateContent` socket | https://aistudio.google.com/docs/live-api/live-interactions |
| Audio in | PCM 16-bit mono at 16 kHz, base64 in `input.audio.append` | same, "Wire events reference" |
| Pictures in | JPEG in `input.video.append`, at most 1 a second; faster ones "are dropped silently". At most 1280 pixels on the longer side is advised for a screen | same, "Live video frames" |
| Text in | `input` sends a text turn; `interaction.update` overwrites the system instruction in a running session and asks for no reply | same |
| Output | Speech only: the live models "only support the `AUDIO` response modality". A transcript of the speech comes beside it. Actions come as `function_call` | https://aistudio.google.com/docs/live-api/capabilities, "Response modalities" |
| Does it write while listening? | No. It is "turn-based dialogue with barge-in" | live-interactions, "Supported models" |
| How a turn ends | Its own detection (`vad_mode: "auto"`, with `silence_duration_ms`), or `"manual"` with `input.audio.activity_start` and `…activity_end`, on the WebSocket only | same, "Manual voice activity detection" |
| Interruption | Speech interrupts by itself and `output.interrupted` says so. There is no "stop this reply": `interaction.cancel` ends the whole session | same |
| Session length | A connection lasts up to 60 minutes, and the service says `interaction.requires_reconnection` before it closes one. The session lives up to 24 hours and is picked up again by its id; without a client it is kept 1 hour | same, "Handle server reconnection" |
| Keep-alive | None is asked for (Duplex is the one that needs silence sent) | same |
| Limits | 131,072 input tokens, 65,536 output tokens | https://aistudio.google.com/docs/models/gemini-live-1 |
| Price, paid tier | Text $0.75 in, $4.50 out per 1M tokens; audio in $3.00 per 1M or $0.005 a minute; image or video in $1.00 per 1M or about $0.015 a minute at 1 FPS; audio out $12.00 per 1M or $0.018 a minute. A free tier exists | same, "Pricing" |
| Usage | The page says `usage_update` with each turn's tokens. Not so on `gemini-live-1` (captured 19 December 2026, typed and spoken): no `usage_update`, and a `usage` on an `in_progress` `interaction.status_update` after the reply's lines and before the status that ends it, holding the session's running total. No cached tokens were reported, though every reply reads the conversation again; the model's spoken words reported no output tokens | live-interactions, "Wire events reference"; `Tests/ModelTests/Streams/live-gemini-typed.session` |

- **The limit:** a function call arrives whole. The lines inside one call are handed out
  together, not one by one as they are written. The first action still starts on the first
  call, and the model is told to make that call as soon as it knows the first commands.
- **What it says aloud is not played.** The transcript of it becomes a `say` line.
- **Stop:** because the API cannot stop one reply, FlyHigh answers the open function calls as
  cancelled and drops what that turn still sends until the user asks again.

## OpenAI GPT-Live-1.1: not built

- It takes audio and text and no picture
  (https://developers.openai.com/api/docs/models/gpt-live-1.1), so it cannot see the screen.
- It does not act itself. It "handles a spoken conversation while a backend agent looks up
  information, uses tools, and completes tasks"
  (https://developers.openai.com/api/docs/guides/live). The second model would be the
  turn-based engine FlyHigh already has.
- So it would be a paid way to hear, in front of the turn-based engine: $0.05 a minute while
  active, which is $3.00 an hour (60 × $0.05), against Hearing's speech to text on the Mac,
  which costs nothing and sends no audio anywhere.

## Google Gemini Live Duplex 1: not built

- "No mid-session discrete text turns", and updates to the system instruction are rejected
  (https://aistudio.google.com/docs/live-api/live-interactions, "Supported models"). The live
  map, the clock and typed requests cannot reach it.
- "Don't use it in always-on applications" (https://aistudio.google.com/docs/live-api/duplex).
- Declared tools "may occasionally be delayed or skipped" (same page), and tools are the only
  way it could act.
- Over a WebSocket it must be sent silence every 100 to 500 ms, and that silence is billed at
  the full rate: $0.105 a minute with video, which is $6.30 an hour (60 × $0.105).

## What an hour of listening costs

The services bill what they are sent. These sums are for one hour in which everything is
streamed and nobody stops talking, the worst case; prices as in the tables above.

| Service | Sum | An hour |
|---|---|---|
| GPT-Realtime-2.1, audio | 1 token per 100 ms = 36,000 tokens an hour; 36,000 × $32 ÷ 1,000,000 | $1.15 |
| GPT-Realtime-2.1 mini, audio | 36,000 × $10 ÷ 1,000,000 | $0.36 |
| Gemini Live 1, audio | 60 minutes × $0.005 | $0.30 |
| Gemini Live 1, audio and one frame a second | 60 × ($0.005 + $0.015) | $1.20 |
| GPT-Live-1.1, active | 60 × $0.05, before the second model | $3.00 |
| Gemini Live Duplex 1, with video | 60 × $0.105 | $6.30 |

- On OpenAI the sum is smaller in practice: with its own detection on, silence is not counted.
  But every reply reads the conversation so far again, at the cached price where the cache
  matches. What a frame costs in image tokens is not stated on the pages; the engine reports
  what each reply used. Measured on 19 December 2026 for an 800 by 500 picture: 323 image
  tokens on GPT-Realtime-2.1; on Gemini Live 1, 1,092 inside a typed turn and 273 streamed as
  video.
- **The setting.** `LiveSettings.streaming` is `whileAsking` by default: audio and frames are
  sent only from the start of a request (with the half second before it) until 15 seconds
  after the last speech, reply or result. The connection itself stays open, which neither
  vendor charges for, so a request does not wait for a connection: the default costs no
  speed. `always` streams everything, for when nothing on the Mac says that speech started.

## Whose speech detection

Both services can find the end of a request themselves, and both can be told. The engine does
either (`LiveSettings.speechDetection`), and the engine bench times both: `live/service`
against `live/push` and `live/hearing`. On OpenAI, Hearing's open listening was no faster than
the service's own detection, so the service's is the default. The numbers are in `AGENTS.md`,
"The engine bench".

## What the real services did, 17 December 2026

- **GPT-Realtime-2.1** passed the live check three times running, typed and spoken, with both
  kinds of speech detection, and gave valid command lines in all 36 bench runs. In one of them
  it clicked at 1400,860 in a 1280 by 720 frame.
- **GPT-Realtime-2.1 aims poorly at what it only sees** (19 December 2026, FLY-46, 245
  requests, `make bench ARGS='aim'`, the table in `AGENTS.md`, "The aim bench"). Asked to
  click a drawn button, typed or spoken, on frames of 800 by 500 to 1568 by 882, it hit it
  in 8 of 48 replies after FlyHigh began sending frames at the size it keeps, typically 60
  pixels off and up to 255; GPT-6.1 Terra hit 24 of 24 within 3 pixels. Before that change
  its spoken clicks on the larger frames lay in the shrunk picture's pixels, 173 pixels off
  in the median. Thinking `low` and the frame inside the request's message did not help.
  Given the buttons as live-map lines it named the right one by `#ID` 48 of 48 times.
- **GPT-Realtime-2.1 mini** failed the live check three times out of three. It clicked beside
  the drawn button (600,230 and 382,218 for a button spanning 340 to 460 by 220 to 280) or
  wrote no click, and twice it wrote lines that are not commands: `open NAME Safari` and
  `doneopen NAME "Safari"`. It is left out of the models offered.
- **Gemini Live 1** passes the live check, typed and spoken, with both kinds of speech
  detection, and was the fastest in the bench (955 ms from the end of speech to the first
  command with push to talk). It is offered, labelled Experimental (Tilak, 20 December 2026,
  FLY-47), for what follows:
  - Its coordinates are on a scale of 0 to 1000 across and down, not in frame pixels, also
    when told to use pixels: `click 500,500` for a button at 400,250 in an 800 by 500 frame,
    and `click 170,819` for one at 160,410. This no longer stands against it: the model's
    choice states the scale and the loop maps by it (`AGENTS.md`, "The scale a model writes
    in").
  - Some of its lines are not the grammar's: `click 670, 962`, `click 41 121`,
    `open -a Finder`, `hotkey desktop`. On 19 December 2026, 19 of 36 drawing lines were not
    either: mostly `line X1,Y1 X2,Y2` with a space, and the colour `none` (FLY-89).
  - Its scroll amounts and drawing sizes are one number on a scale that is not the same length
    across as down. What it wrote, and how FlyHigh reads them, is in `AGENTS.md`, "The scale a
    model writes in" (FLY-47).
  - A frame streamed just before a typed turn was not seen; the engine now puts the frame
    inside the turn. With push to talk it heard "Stop" as "star" three times out of three.
- **Google refused the test key at first** with "The Gemini API free tier is not available for
  this project". The key's project had to be on the paid tier, and that took some minutes to
  take effect after billing was set up.

## Sign in with ChatGPT cannot use these models

Using a ChatGPT plan from another app goes through the Responses API only: "Use the public
Responses API endpoint above for this ChatGPT plan usage flow", and "Audio/video input, the
Files upload API, and the transcription API are not supported by this flow"
(https://developers.openai.com/siwc/llms-full.txt, "Call the Responses API" and "Preview
limitations"). The Realtime and Live endpoints are not part of it. The always-listening engine
on OpenAI therefore needs an API key; a ChatGPT plan can only drive the turn-based engine.

## Not checked

- The recorded sessions the tests replay (`Tests/ModelTests/Streams/live-*.session`) were
  written from the pages above, not captured. The live check then held the same code against
  both real services.
- How Gemini Live 1 counts silent audio that is streamed to it.
