# FlyHigh

Talk to your Mac, or type, and FlyHigh works your apps for you. An open-source macOS app that
uses your own model key, your ChatGPT plan or your installed Claude Code. No account with us,
no server of ours, nothing to pay us.

**FlyHigh is early.** Type a task into the command bar, or press its microphone and say it,
and FlyHigh carries it out in the app in front, with its own pointer, pausing before anything
risky and stopping when you take over or say "stop". You can choose a model and connect a
plan or verify a provider key. Setup ends with two practice tasks in a sample Reminders and a
sample Mail: FlyHigh carries each out with your model and its own pointer, as it would a real
task, and nothing but the sample can change.

`make vm-test ARGS=overlay` tries FlyHigh's separate feather pointer and on-screen notes
inside a virtual Mac. It types only in the guest, compares input times with and without
Quill, and saves previews over Submit in both appearances, a checkbox, text, a dark
background and an indigo button. `motion.mov` shows the pointer moving and clicking.
Guest timings are not real Mac speed measurements.
The shaft points at the action. The feather leans slightly in flight and flexes and
darkens on click. Reduce Motion keeps it still. Dashes inside the edge show waiting.
A pause badge appears when you take over.
Show pointer and On-screen notes in the feather menu switch both off and on. Hover over a mark to reveal its ×.
Right-click the × for Clear all.

## What you need

- A Mac with Apple silicon, on macOS 26 or later.
- Xcode 26 or later (Swift 6.2 or later).
- [XcodeGen](https://github.com/yonaskolb/XcodeGen): `brew install xcodegen`.

## Build

```sh
make app     # builds .build/xcode/Build/Products/Release/FlyHigh.app
make run     # builds and opens it
```

Open FlyHigh from the menu bar. Choose **Run setup** to repeat setup, or **Settings** to
change your model, shortcut or screen sharing. One-app sharing requires you to pick an app.
Under **Models**, choose how to connect. **Data sharing** says who receives your requests and pictures.

- **OpenAI:** choose **Sign in with ChatGPT**, then **Continue with ChatGPT**. Finish in your
  browser. Eligible requests use your plan or credits. **Manage usage** opens ChatGPT’s limits.
  Sign out in **Account**. FlyHigh keeps tokens in your login Keychain.
- **Claude:** the slower option runs Claude Code installed on this Mac. Sign in separately
  with `claude auth login` in Terminal, then choose **Check again**. The time to first action
  comes from replies on this Mac. FlyHigh never gets your Claude credentials.
- **API key:** available for both providers and the only option for Gemini. Verification sends
  the key directly to the provider. FlyHigh saves it in your login Keychain. Keys are billed
  separately. FlyHigh never switches to a key when your plan reaches a limit.
- **Always-listening models:** after the usual models, the list offers two that hear you and
  see the screen as you speak, each with an API key. **GPT-Realtime-2.1** (OpenAI) acts well on
  the buttons, fields and menus an app lists, and often misses what it can only see in the
  picture. **Gemini Live 1** (Google) is marked **Experimental**: it starts acting soonest after
  you speak, but some of its commands come out malformed and fail, many of its on-screen notes
  are not drawn, some lines it draws come out too thick or thin, and in tests it heard "stop"
  as another word.

**Speed** saves the pointer speed. **Safety** saves the pause length and individual app
exceptions. Allowing System Settings covers the whole app, not just Privacy & Security.
Payment, permanent deletion and password entry always pause.

Press Control+Space by default to show the command bar, ready for typing. It widens
as you type, wraps longer requests and scrolls after eight lines. Shift+Return inserts a line
break. Return submits the request, and FlyHigh starts on it at once in the app in front. The
bar shows what it does, counts down before a risky step (press Now to go ahead, Cancel to
stop), and says why when it stops. A message it writes goes into the app you named, unsent:
FlyHigh asks first and sends only when you press **Send** or say yes, with no countdown;
Cancel or a spoken no leaves the draft where it is. Moving or typing yourself hands the task
back to you; **Resume** in the bar or the feather menu carries on. Escape twice stops everything.
The bar is there only while you use it. Escape empties the field, and closes the bar once
the field is empty; a click elsewhere closes it too, and what you typed is there when it
opens again. A task's answer appears only in the command bar, even with **On-screen notes**
off. The result, or a failure you can only read, goes away after five seconds unless you
dismiss it sooner. A failure you must fix, such as a missing key, stays until you fix or dismiss it.

Spoken commands start as soon as you stop speaking, with no click, and FlyHigh keeps
listening: say the next one while the first runs and it waits its turn. Start with "No, …" to
change the one that runs; say "stop" to stop it and clear the rest. FlyHigh stops listening 15
seconds after the last command, or when you press Stop. In the voice queue, **Up next** lists
commands in the order you said them. **Queued** marks a new command; **Updated** means you
changed the running one. **Still listening** means you can speak again. Stop clears the list.
A **Send** or **Cancel** question has no timer: review the draft in the destination app, not
in the bar. When FlyHigh waits before a step, saying "yes" or "no" answers it.

FlyHigh includes a small helper that keeps the shortcut working after you quit FlyHigh:
pressing it opens FlyHigh again. The helper is off until you switch it on, does nothing but
listen for the shortcut while FlyHigh is not running, and needs no permission. macOS lists it
under System Settings > General > Login Items & Extensions, as FlyHigh under App Background
Activity, where you can also switch it off. Use **Settings → Shortcut** to turn on the helper
or start FlyHigh at login. From a terminal:

```sh
open -n .build/xcode/Build/Products/Release/FlyHigh.app --args --shortcut-helper on   # or off
open -n .build/xcode/Build/Products/Release/FlyHigh.app --args --start-at-login on    # or off
```

If your keychain holds a Developer ID Application certificate, the build signs with it and macOS
remembers the permissions you grant. Otherwise the app is signed ad hoc and macOS asks again
after each rebuild.

## Permissions

Setup shows Screen Recording, Accessibility and optional Microphone access. Open each pane
of System Settings from there. For Screen Recording and Accessibility, drag the FlyHigh
icon from the floating card into the list, or copy the app path and use the + button.
Turn on FlyHigh in the list. Dragging alone does not grant access. Restart FlyHigh after
allowing Screen Recording. Setup checks again while Settings is open. On a new grant it
closes Settings if it launched it with just one window. An existing session stays open.
Setup comes forward and continues once both required permissions are usable.
If the switch is on but access is still denied, check that you
added the running copy. A switch for an older ad-hoc build does not authorize a new one.
Use the same signing identity across builds and add the current app from the card.

To check all three permissions from a terminal:

```sh
make permissions
```

## Test and measure

```sh
make test                        # the tests
make bench                       # the speed bench, 20 runs
make bench ARGS='--capture'      # screen capture alone: frame rate, encoding, idle cost
make bench ARGS='--help'         # its options
make bench ARGS='hands'          # every command FlyHigh can carry out, timed, 20 runs
make bench ARGS='hands --help'   # its options
make bench ARGS='loop --dry'     # one task turn end to end, without acting; safe while you work
make bench-hearing               # times speech to text on recorded phrases
make shortcut-check              # try the shortcut helper on this Mac; posts no input
```

The benches open a small fixture window, then move the pointer and type into it, so keep your
hands off the keyboard and pointer while they run. The first prints, per run and as p50 and p95,
how long a captured frame takes to reach FlyHigh and how long posted input takes to reach an
app. The second waits until the keyboard and pointer are still, then runs each command and
prints how long it took. Both write the raw runs to `bench-results/`. The terminal you run them
from needs the Accessibility permission, and the first also Screen Recording. What each number
means is in [AGENTS.md](AGENTS.md#the-speed-bench).

```sh
make vm-setup    # once: makes a virtual Mac for checks that click and type (27 GB download)
make vm-test     # runs those checks in it; nothing clicks or types on your own Mac
```

Checks that post real input run in a virtual Mac with no window, made with
[Tart](https://tart.run) (`brew install openai/tools/tart`). Each run starts from a clean copy
and leaves results and pictures of the guest's screen in `vm-results/`. How it works, how to
add a check and what a virtual Mac cannot test are in
[AGENTS.md](AGENTS.md#checks-that-really-click-and-type).

```sh
make bench ARGS='model'     # time real model providers; needs their keys in the environment
```

The model bench sends a screenshot and a request to each provider whose key it finds
(`OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY`) and prints how long the first command
takes to come back. It clicks and types nothing, and every request is billed to your key. If
Claude Code is installed and signed in, it is timed too, billed to that sign-in.

```sh
make bench ARGS='model --plan'   # the same on a ChatGPT plan; signs in with ChatGPT in your browser
```

With `--plan` the bench asks OpenAI on your ChatGPT Plus or Pro plan instead of a key. The
first run opens your browser to sign in with ChatGPT; requests then count against your plan.
The app has no screen for this sign-in yet.

```sh
make bench ARGS='live'      # both engines on the same spoken requests; needs model keys
```

The engine bench plays recorded phrases to the turn-based and the always-listening engine and
prints how long each takes from the end of speech to the first command. It needs
`OPENAI_API_KEY` or `GEMINI_API_KEY`, and every request is billed to your key. It clicks and
types nothing and does not use the microphone. See
[AGENTS.md](AGENTS.md#the-engine-bench).

```sh
make bench ARGS='loop --dry --voice'   # one spoken task end to end, from the end of speech
```

With `--voice` the loop bench speaks its request with the system voice into a file and plays
that to FlyHigh in place of the microphone, then times from the end of the speech to FlyHigh's
first action. `--live-stand-in` does the same on the always-listening engine. `--dry` acts on
nothing, so it can run while you use the Mac. See
[AGENTS.md](AGENTS.md#how-fast-a-turn-is).

```sh
make bench ARGS='safety'    # time the safety rules; touches nothing
```

The hearing bench plays short recorded phrases to the speech-to-text code and prints how long
the first words and the final text take. It uses neither the microphone nor the pointer, so the
Mac can be used while it runs. What it measures is in [AGENTS.md](AGENTS.md#the-hearing-bench).

## Contributing

[AGENTS.md](AGENTS.md) describes how the code is organised and the rules it keeps.

## Licence

[MIT](LICENSE).
