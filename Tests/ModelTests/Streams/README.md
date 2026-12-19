# Streams the offline tests replay

Each file is one provider's reply as it arrives over HTTP: server-sent events, one `data:` line per
event.

These were written by hand from the vendors' documented event shapes on 17 December 2026, not
captured from a live call, because no test key existed when the module was built. When a stream
captured from a real request differs from one of these, replace the file with the captured one.

| File | Shape taken from |
|---|---|
| `openai-*.sse` | https://developers.openai.com/api/reference/resources/responses/streaming-events |
| `anthropic-*.sse` | https://platform.claude.com/docs/en/build-with-claude/streaming |
| `gemini-hydrogen.sse` | https://aistudio.google.com/api-reference/generate-content/stream-generate-content |
| `local-chat.sse` | Chat Completions chunks, as OpenAI-compatible servers send them |

`openai-repeated-events.sse` is `openai-terra.sse` with every text event sent twice under the same
sequence number.

`openai-plan-limit.sse` is a reply on a ChatGPT plan that fails after it has begun: "A usage-limit
error can arrive as `response.failed` with `subscription_sharing_usage_limit_exceeded`"
(https://developers.openai.com/siwc, "Models and inference", step 3). The answers of the sign-in
itself (token endpoint, signing keys, model list) are written in `ChatGPTPlanTests.swift`, from
the shapes in the same documentation.

## Live sessions

`live-*.session` files are sessions with a live service over a WebSocket, for the
always-listening engine. A line that starts with `> ` names the type of the client message the
recorded service waits for; the lines after it are what the service then sends, one JSON
message per line. `! drop` breaks the connection at that point, `! close` ends it cleanly, and
`===` starts the next connection. They were written by hand from the documented event shapes
too, on the same day and for the same reason, except where the table says captured.

| File | Shape taken from |
|---|---|
| `live-openai-*.session` | https://developers.openai.com/api/reference/resources/realtime/server-events |
| `live-gemini-*.session` | https://aistudio.google.com/docs/live-api/live-interactions, "Wire events reference" |
| `live-gemini-typed.session` | Captured from `gemini-live-1` on 19 December 2026: four typed turns of one session, the first two with a picture. The client's `input.video.append` and the model's thought text (`step.delta`) were left out. Its usage is the shape the service really sends, not the page's `usage_update`; `live-gemini-spoken.session` carries usage in that shape too |

## Claude Code

The `.jsonl` files are what the Claude Code program prints with `--output-format stream-json`:
one JSON object per line.

| File | Where it comes from |
|---|---|
| `claude-code-signed-out.jsonl` | Captured on 17 December 2026 from Claude Code 2.1.351 with an expired sign-in. Folder names and the list of installed plugins were removed. |
| `claude-code-plan-limit.jsonl` | Captured the same day, signed in to a plan that had hit its 5-hour limit. The same was removed. |
| `claude-code-haiku.jsonl` | The first two lines and the frame of the last are from that capture. The reply between them was written by hand from https://code.claude.com/docs/en/agent-sdk/streaming-output ("Message flow"), because nobody was signed in. Replace it with a captured reply. |
