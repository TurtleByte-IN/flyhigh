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
