# FlyHigh

Talk to your Mac, or type, and FlyHigh works your apps for you. An open-source macOS app that
uses your own model key. No account, no server of ours, nothing to pay us.

**FlyHigh is early.** Today it is a foundation: a menu-bar app with a placeholder command field,
the module boundaries the real thing will be built in, fast screen capture, and a speed bench.
It does not yet listen, understand or act. Do not install it expecting an assistant.

## What you need

- A Mac with Apple silicon, on macOS 26 or later.
- Xcode 26 or later (Swift 6.2 or later).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

## Build

```sh
make app     # builds .build/xcode/Build/Products/Release/FlyHigh.app
make run     # builds and opens it
```

FlyHigh appears in the menu bar. Control+Space shows and hides the command field.

If your keychain holds a Developer ID Application certificate, the build signs with it and macOS
remembers the permissions you grant. Otherwise the app is signed ad hoc and macOS asks again
after each rebuild.

## Permissions

FlyHigh needs Screen Recording, to see the screen, and Accessibility, to work your apps. Its
menu shows the state of both and opens the right pane of System Settings. From a terminal:

```sh
make permissions
```

## Test and measure

```sh
make test                      # the tests
make bench                     # the speed bench, 20 runs
make bench ARGS='--capture'    # screen capture alone: frame rate, encoding, idle cost
make bench ARGS='--help'       # its options
```

The bench opens a small fixture window, then moves the pointer and types into it, so keep your
hands off the keyboard and pointer while it runs. It prints, per run and as p50 and p95, how
long a captured frame takes to reach FlyHigh and how long posted input takes to reach an app,
and writes the raw runs to `bench-results/`. The terminal you run it from needs the Screen
Recording and Accessibility permissions. What each number means is in
[AGENTS.md](AGENTS.md#the-speed-bench).

```sh
make bench ARGS='model'     # time real model providers; needs their keys in the environment
```

The model bench sends a screenshot and a request to each provider whose key it finds
(`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`) and prints how long the first command
takes to come back. It clicks and types nothing, and every request is billed to your key.

```sh
make bench ARGS='safety'    # time the safety rules; touches nothing
```

## Contributing

[AGENTS.md](AGENTS.md) describes how the code is organised and the rules it keeps.

## Licence

[MIT](LICENSE).
