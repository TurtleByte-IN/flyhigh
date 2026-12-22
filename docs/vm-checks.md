# Checks that really click and type

Checks that post keyboard or mouse input run inside a virtual Mac with no window, so nothing
clicks, types or comes to the front on the Mac they are started from. CI does not run them.

```sh
make vm-setup                         # once per Mac: makes the clean virtual Mac (27 GB download)
make vm-test                          # every check
make vm-test ARGS='fixture-typing'    # the named ones
make vm-test ARGS='--help'            # options: --list, --app, --tools, --results, --keep
```

## Running the checks

`make vm-test` builds FlyHigh and the test tools (or takes `--app` and `--tools`), copies the
clean virtual Mac, starts the copy with no window, puts the build in, runs the checks and
deletes the copy, also when it is stopped. It exits 0 only when every check passed. A check that
runs longer than five minutes is stopped and counts as failed. Results go to
`vm-results/<time>/` (not committed):

- `summary.txt`: each check, `passed`, `FAILED` or `known` (it passed but for steps marked with
  `known_failure`), and what the Mac it ran on did meanwhile.
- `<check>/log.txt`, and whatever the check saved: pictures of the guest's screen, JSON.
- `<check>/at-failure.png`: the guest's screen when a check failed.
- `host-watch.tsv`: the app in front and the pointer's place on this Mac, once a second
  (`Scripts/vm-host-watch`, which only reads).

macOS runs at most two macOS guests at a time; a third run waits for one to finish.
`make vm-test ARGS='--keep <check>'` keeps the guest up until the command is stopped, and prints
how to run a command in it and how to take a picture of its screen.

## Adding a check

A check is an executable file in `Scripts/vm-checks/`. Its name is the check's name; exit 0 is a
pass. `Scripts/check-vm-checks-doc`, part of `make check`, fails while a check has no row in
"The checks, and what each proves" or a row has no check. A check runs on this Mac and reaches
into the guest with the helpers of `Scripts/vm-lib.sh`:

| Helper | What it does |
|---|---|
| `guest <command>` | Runs a command in the guest's logged-in session: it can open windows, post input and record the screen |
| `guest_sh '<script>'` | The same for a shell script |
| `guest_keys ctrl+space` | Presses keys on the guest's own keyboard, from outside; the only way to fire a global shortcut. `click@X,Y` clicks the guest's own pointer, X and Y fractions of its display from the top left |
| `guest_screenshot <name>` | Saves a picture of the guest's screen into the check's results |
| `guest_record <name>.mov <seconds>` | Starts recording the guest's screen into the check's results, in the background; the only way a check records |
| `recording_ends` | Waits for that recording; ends one that a still screen would keep going ("What the virtual Mac cannot do"). Never fails the check |
| `within <seconds> <command>` | Runs a command until it succeeds |
| `drive <command> …` | Runs `flyhigh-vm-drive` in the guest: works an app the way FlyHigh's loop will (below) |
| `reply <name> [options] <line>…` | `drive reply`, with what happened kept as `$RESULTS/<name>.json` |
| `holds <name> '<jq test>'` | Whether the test holds for that kept reply |
| `map_settles <app>` | Waits until the app's live map has stopped changing: a window that is still opening moves its controls |
| `textedit_fresh [file]` | Opens TextEdit with one document and nothing left of an earlier run |
| `command_bars` | How many command bars FlyHigh shows; its setup and settings windows do not count |
| `guest_quit <process>` | Ends an app in the guest |
| `guest_front <process>` | Brings an app to the front and waits until it is there; opening an app does not always do it |
| `known_failure <issue> "<what should hold>" <command>` | A step that fails because FlyHigh is wrong (below) |
| `fail "<why>"` | Ends the check as failed |

- `$GUEST_APP` is the FlyHigh.app that was just built, in the guest. `$GUEST_BUILD` holds every
  `flyhigh-*` tool of the package. `$RESULTS` is the check's results folder on this Mac and
  `$GUEST_RESULTS` the same folder seen from the guest.
- `guest /usr/bin/open "$GUEST_APP"` starts the app so that macOS answers for FlyHigh itself. A
  tool started with `guest` uses the permissions of the Tart guest agent.
- `flyhigh-vm-drive reply --app <app> '<line>' …` (`Sources/VirtualMacDrive`) does one reply: it
  maps the app, has Safety judge each line, runs the allowed ones through `Hands`, and prints
  JSON. In a line, `{button:Submit}` is that element's `#ID`, `{@button:Submit}` the pixel at its
  middle and `{@pt:X,Y}` the pixel of a screen point. `then` between lines starts the next turn.
  `--as-person` also runs lines Safety refuses. `drive map` prints an app's live map.
- The checks of one run share a guest, in alphabetical order.
- `known_failure FLY-37 "<what should hold>" <command>` marks a step that fails because of a
  filed FlyHigh bug. The check then counts as `known`, and fails once the step passes, until the
  mark is removed.

## The checks, and what each proves

What they print in milliseconds was measured in the guest and is not a speed number.

| Check | What it proves when it passes |
|---|---|
| `answer-once` | Short and multiline answers appear once in the command bar, never in a separate bubble, and disappear with the result after five seconds or on Control+Space. Reads the guest's screenshots in light and dark and with On-screen notes off |
| `app-icon` | Finder draws FlyHigh's own icon, not the generic one, at 16 to 512 points, a white shape on a blue tile, and FlyHigh's menu bar item is a picture, not a word. Pictures: Finder with large icons, small icons and a list, and the menu bar item, each light and dark |
| `bar-bench` | The bar bench: the command bar opened by Control+Space 20 times, and the first time after each of five starts of FlyHigh, every opening timed from outside and by FlyHigh's own marks, with FlyHigh's memory before and after |
| `command-bar-hides` | The command bar is on screen only while it is in use: none at launch; Control+Space opens it ready for typing (the time to open is printed); Escape empties a field with text and closes an empty one; a click elsewhere closes it and the text comes back when it opens again; a typed task's Done shows and goes by itself; a failure the person can only read (no commands, a model that cannot be reached) goes by itself; a missing key stays until dismissed |
| `command-messages` | With a missing app selected for sharing, the last line of the recovery instructions clears the Command failed badge. Picture: missing-app |
| `fixture-typing` | A click, a typed sentence and a second click, posted through Hands, arrive in the fixture app in that order |
| `full-screen` | In a full-screen space FlyHigh maps the app whole, types by accessibility and by keys, clicks by picture coordinates and leaves the pointer where it was; an app whose window is in another space still takes accessibility actions |
| `global-shortcut` | Control+Space, pressed on the keyboard, opens the command bar and closes it again, on a first run and for a returning user. FlyHigh's setup window is not taken for the bar |
| `hands-apps` | Every kind of line of the grammar does what it says in TextEdit and Calculator, read back from outside; the pointer is back after every reply. A menu of the menu bar opens with the pointer left alone, also with it resting on the bar, and no other menu opens; clicked with the borrowed pointer after keys, the menu keeps the pointer until a menu item closes it; a live map started while a menu is open lists its items. Prints which lines borrowed the pointer |
| `hands-bench` | The Hands bench, 20 runs with the pointer left alone and 20 with it taken over: every command ran, the pointer was back after every step, none of FlyHigh's events was taken for the user's; the maps of Finder and TextEdit were walked whole |
| `listen-without-voice` | The feather menu's Start listening, on a Mac that cannot hear (no microphone, no speech model): the bar listens, then ends in its error look with the reason, seen in `no-voice.png`; FlyHigh keeps running and macOS shows no question about the microphone. The bar's text cannot be read back through accessibility, so the picture is the proof of the words |
| `login-item-approval` | With the helper on, FlyHigh is listed in Login Items & Extensions; switched off there, the helper needs approval and stops; switched back on, it runs again |
| `loop-bench` | The loop bench with its stand-in model: 20 tasks on the fixture, each carried out by the app's own loop and parts, finish with the words submitted, and every span of a turn is measured |
| `loop-busy-app` | `loop-first-task` with a fixture that answers nothing for five seconds after its field was given the keyboard focus, setup's window in front: FlyHigh waits for it to answer, brings it forward, and the task runs to Done |
| `loop-first-task` | `loop-typed-task` from fresh sharing settings, as on a new Mac, with FlyHigh's setup window brought in front of the fixture before the task is typed: the typed task runs to Done with no app chosen and the whole screen not shared, the first turn sends the fixture's live map, and every picture FlyHigh sent shows the fixture alone, the menu bar black |
| `loop-open-app` | A typed task "Open Mail" opens Mail, as on a new Mac with its first-run window, and the task goes on in it: the next turn's live map is of Mail, a click in its menu bar runs, the task ends done and Mail is running and in front. The same for Notes, Calendar, and Mail opened before. `open-app-front.log` has the app in front every tenth of a second |
| `loop-real-model` | `loop-bench` with GPT-6.1 Terra and with Gemini 4 Hydrogen, three tasks each, all finished. Only with `FLYHIGH_LIVE=1`: it bills our keys, which reach the guest from Doppler on standard input |
| `loop-permission-prompt` | A real permission prompt (the camera alert) comes in the middle of a typed task, while the stand-in model holds its last line: the command bar says macOS asks, with the prompt's own first line; no click or key reaches the fixture or the prompt and the model is not asked while it is up; once its process is ended the model is asked again with a new frame and the note that the user answered, and the task finishes. A second task holds shift when the prompt comes and is stopped with Cancel: shift is let go, nothing is clicked and the model is asked nothing more. Each failure names its part |
| `loop-question-due` | With macOS's screen recording question falling due while FlyHigh runs, a task typed with spaces stays in the command bar letter for letter, with no alert and no System Settings; once sent, macOS asks before FlyHigh acts and nothing reaches the fixture; once answered, the task is carried out and FlyHigh notes that macOS asked |
| `loop-spoken-bench` | Spoken tasks on the always-listening engine: a request recorded with the system voice is played to Hearing in place of the microphone, Hearing's sound and speech marks reach the engine through the loop, and the loop carries out its reply on the fixture with the hands acting for real; five tasks with a stand-in model, all finished, with `speech_end_to_first_action_ms` measured. Sound only, since the guest cannot turn speech into text ("What the virtual Mac cannot do"). With `FLYHIGH_LIVE=1` also GPT-Realtime-2.1, three spoken tasks |
| `loop-spoken-queue` | Three spoken commands in a row, from one recording played to Hearing in place of the microphone, each started by the loop as soon as Hearing found its end, with no click, and carried out on the fixture in the order said, on both engines with the stand-in: the fixture reports "apple", "banana" and "cherry" submitted in that order, two runs each. Once with each command done before the next is said, once with the stand-in slowed to four seconds a reply so the second and third wait their turn. The words of each request are given from the script when its speech ends (`--known-words`), since the guest cannot turn speech into text. With `FLYHIGH_LIVE=1`, instead, GPT-6.1 Terra and GPT-Realtime-2.1, two runs each |
| `loop-typed-task` | A task typed into FlyHigh's command bar on the guest's keyboard is carried out on the fixture, sharing the whole screen: the fixture reports Submit pressed with the task's words, the bar says done, and the pictures FlyHigh sent show the menu bar. The model is `flyhigh-scripted-model`, a stand-in Chat Completions server, which keeps each picture (`frame-N.jpg`). The task is recorded as `task.mov` |
| `model-picker` | Settings' model picker lists GPT-Realtime-2.1 after the turn-based models and Gemini Live 1 after it, as "Google · Gemini Live 1 (Experimental)"; chosen, Gemini Live 1 is saved as the always-listening engine on Google and "Experimental" shows under the picker. Pictures: `picker-open`, `gemini-live-light`, `gemini-live-dark` |
| `overlay` | The pointer overlay's preview appears in each of its looks (light, dark, small, text, background, indigo), with a picture of each and a recording of its motion, and its bench completes 100 runs |
| `password-field` | The map marks a password field secure, Safety pauses before typing into it, the text arrives whole with secure input on, and no other program can read it back. With the fixture behind TextEdit, a password and a shortcut with text typed for it arrive in the fixture and never show in TextEdit |
| `permission-notifications` | A click is allowed on a posted notification and refused on the question whether an app may notify and on the background-activity notice |
| `permission-prompts` | Sixteen permission prompts and the first opening of a downloaded app are raised, and for each: the watch names the expected process, its words are read, every action is refused, it stays unanswered, and nothing is reported once it is gone |
| `permission-state` | With setup open, each permission taken away while FlyHigh runs turns its row to Not allowed within 5 seconds, and Screen Recording and Accessibility given back turn it to Allowed, without a restart. A task kept waiting by the stand-in model stops when Screen Recording or Accessibility is taken away, the bar says which, and the model is asked nothing more. Every grant is put back at the end |
| `permissions` | A new build keeps the Screen Recording and Accessibility grants of the guest |
| `posted-shortcut` | Keys posted with FlyHigh's signed identity fire another app's global shortcut, FlyHigh's own Control+Space and the system's Spotlight |
| `practice-tasks` | Setup is clicked through to its practice step with a local model and no key, and both practice tasks are carried out by the task loop: the sample Reminders shows “Order prints” ticked and setup offers Finish, the sample Mail holds the thank-you. Each reply of `flyhigh-scripted-model` also holds a line that would reach outside the sample (open TextEdit, Command-Q): TextEdit never opens and FlyHigh keeps running. Pictures light and dark; the Reminders task is recorded as `practice.mov` |
| `release-download` | The newest release's `FlyHigh.dmg`, downloaded from GitHub (or the image `FLYHIGH_RELEASE_DMG` names) and marked as a browser marks a download, carries its ticket, and Gatekeeper takes the image, the installed app and its helper as notarised Developer ID; copied into Applications and opened, macOS's question for an app from the internet says Apple checked it and found nothing, Open is clicked on the guest's own pointer, and FlyHigh shows its setup window; switched on, the helper runs from the copy in Applications. Pictures `first-open` and `setup`. |
| `screen-recording-ends` | A recording of a still screen, made through `guest_record` and `recording_ends`, is over within 15 seconds of its start with a movie of its full 3 seconds, and the app in front stays in front |
| `screen-recording-question` | From no record of macOS's screen recording question: setup's Screen Recording step brings it, and once it is answered setup has the keyboard again; a task typed afterwards stays in the command bar, letter for letter, with no alert and no System Settings; with the question due again (macOS's record gone, FlyHigh's own a month old) FlyHigh asks when it starts, before any task, and the next typed task stays in the bar. |
| `send-needs-yes` | A task "Write <words> and send it" writes the words into the fixture's field (its button named Send) and the command bar asks "Send this message?"; nothing is sent in 5 seconds, longer than any default countdown; the feather menu's Send sends it and the task ends. A second task answered with Cancel leaves the words in the field, unsent, and the model is asked nothing more. Pictures `asking` and `cancelled` |
| `settings-pages` | FlyHigh tells the page of System Settings, and an everyday page is open to it: the click on Appearance in the sidebar and on Dark. Privacy & Security is refused by every way in: the sidebar, a search result, a link given to `open`, a link typed, and at the first action after a link in another app opened it. `open` opens a link to a settings page, a file and a web address. A click by id on a text area that holds a link runs. Real clicks and typing; the page is read from outside FlyHigh |
| `setup-stays-behind` | With setup's window open, a task that holds shift brings the fixture forward, and the feather menu used twice meanwhile leaves the fixture in front for two seconds; the task then finishes, and the feather menu used after it brings setup back to the front |
| `shortcut-handover` | `flyhigh-shortcut-check --handover`: FlyHigh starts 24 times (4 rounds of six ways it meets its helper) and the shortcut ends with it every time, within 3 seconds, and stays so. Presses nothing |
| `shortcut-helper` | `flyhigh-shortcut-check --press real` with the shortcut really pressed: with FlyHigh quit the helper opens it with the command bar, with FlyHigh running one press is one toggle; and its twenty steps of who holds the shortcut |
| `speed-bench` | The speed bench's 20 turns of capture, stand-in model and hands complete and leave the pointer where it was; the capture bench's checks on real pictures hold |
| `typing-at-once` | The task typed at once after each way the bar gets ready for typing arrives whole in the command bar and nothing in TextEdit: "Type a command" with the bar hidden (in a FlyHigh just started and in one that showed its bar before), chosen by an assistive app, a click of the pointer, or the arrow keys and Return; with the bar already open; Control+Space alone; the moment the bar closed; and after the helper opened FlyHigh. Left with Escape, the menu gives the keys back to TextEdit |

## What still needs a real Mac and a person

- Speed: the guest shows that the benches run, not how fast.
- macOS 27: the guest is macOS 26.6.2, and System Settings is laid out differently on 27.
- A Developer ID build firing another app's global shortcut with System Integrity Protection on.
- Clicking Allow in the consent windows for Screen Recording, Accessibility and the microphone.
- The microphone, with its echo cancellation and a person's own voice; a second display; a
  trackpad.
- Whether the icon, the glyph and the command bar look right.

## How the virtual Mac is made

- [Tart](https://tart.run) (`brew install openai/tools/tart`) runs the guest on Apple's
  Virtualization framework. `tart exec` starts commands in the guest's logged-in session without
  a network, and `tart clone` makes a fresh copy for each run.
- The guest is Cirrus Labs' image `macos-tahoe-base`, pinned by digest in `Scripts/vm-lib.sh`:
  macOS 26.6.2, one 1024 by 768 point display at 2x, a user `admin` logged in at boot, and System
  Integrity Protection off.
- `make vm-setup` starts that image once, runs `Scripts/vm-guest-setup` in it and keeps the result
  as `flyhigh-clean-<version>`. After `VM_SETUP_VERSION` in `Scripts/vm-lib.sh` is raised,
  `make vm-test` asks for a new clean state.
- `Scripts/vm-guest-setup` writes FlyHigh's Accessibility, posting events, listening to events,
  Screen Recording and microphone grants into the guest's permission database, for a signing
  certificate made in the guest. `make vm-test` signs each build with it inside the guest, so the
  grants hold for every build. The key never leaves the guest.
- Everything is in `~/.tart`: about 17 GB. `tart list` shows what is there; `tart delete <name>`
  removes one.

## What the virtual Mac cannot do

| What | Why |
|---|---|
| Speed numbers | The guest has no hardware JPEG encoder, and its timing is slower and uneven |
| The microphone | The guest is started with `--no-audio`; with audio on, Tart joins it to this Mac's own microphone and speakers. Recorded audio is played to `Hearing` instead |
| Speech to text | The guest has no speech model and cannot fetch one. `loop-spoken-bench` uses the sound and speech marks alone (`--sound-only`), `loop-spoken-queue` gives the words from the script (`--known-words`) |
| A global shortcut fired by posted keys, as on a user's Mac | System Integrity Protection is off in the guest. `guest_keys` presses the virtual keyboard from outside |
| More than one display | Tart gives a guest exactly one |
| FlyHigh's own consent windows | The grants are written directly |
| Prompts for files and folders, system audio, a system extension, Touch ID | macOS asked nothing, or the guest has no sound device, entitlement or sensor |
| macOS's protections | System Integrity Protection is off, so what the guest allows may be refused on a user's Mac |
| The monthly question whether an app may keep recording the screen | `make vm-test` dates its next reminder 2099 (`screen_recording_record` in `Scripts/vm-lib.sh`); `screen-recording-question` removes that record for itself |
| Recording a still screen with `screencapture -V` alone | It ends only on a frame after its length, and a still screen sends none. `guest_record` and `recording_ends` handle this |
