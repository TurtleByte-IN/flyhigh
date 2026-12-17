# Skydive study

What OpenAI Skydive does and how it is built, as far as we can see from outside. Where Freefall, the
open-source clone, loses time. What both mean for FlyHigh.

Written 17 December 2026 for FLY-3. Build threads read this instead of rediscovering it.

## How to read this

Every claim names its source. There are four kinds.

- **Binary.** A string or symbol name inside the installed Skydive app. This proves the app *can* do
  something. It does not prove the app *does* it for an ordinary user. Many strings belong to
  developer settings. Nothing here was observed by running Skydive. It was never run, its network
  traffic was never captured, and its user data was never opened.
- **Bundle.** A file inside the app bundle, given as a path below `Skydive.app/Contents/`.
- **URL.** A page of OpenAI, Google or Anthropic, read on 17 December 2026.
- **Freefall.** A file and line in `walidboulanouar/freefall` at commit `8fc22dd`
  (`8fc22dd0255aebf05d1aa777dd2920ebdcdd472a`, the head of `main` on 17 December 2026).

Quoted strings are short and exact. A gap inside a quoted string, written `…`, is a value the app
fills in at run time; the number itself is not in the binary.

Lines marked **Inference** are our reading of the evidence. Lines marked **Recommendation** are
proposals. Lines under "Open questions for Tilak" are his to decide.

### The Skydive build that was read

| Fact | Value | Source |
|---|---|---|
| Path | `/Applications/ChatGPT.app/Contents/Resources/Skydive.app` | Bundle |
| Bundle id | `com.openai.sky.dive` | Bundle: `Info.plist` |
| Version | 26.1213.1002518 (build 1002518) | Bundle: `Info.plist` |
| Minimum macOS | 26.0 | Bundle: `Info.plist`, `LSMinimumSystemVersion` |
| Architecture | arm64 only | `codesign -dvvv`: "Mach-O thin (arm64)" |
| Signed by | Developer ID Application: OpenAI OpCo, LLC (2DC432GLL2), hardened runtime | `codesign -dvvv` |
| Signed on | 14 December 2026 | `codesign -dvvv`, Timestamp |
| Source commit | `8669f6d18f21afd95f8c96c3555a3cce6f89c687` | Bundle: `Info.plist`, `SkydiveCommitSHA` |

To repeat the binary findings:

```sh
S=/Applications/ChatGPT.app/Contents/Resources/Skydive.app/Contents
strings -n 6 "$S/MacOS/Skydive" > /tmp/skydive-strings.txt   # long strings
strings -n 3 "$S/MacOS/Skydive" > /tmp/skydive-strings3.txt  # short verbs such as move, click
plutil -p "$S/Info.plist"
codesign -dvvv --entitlements - "$S/.."
otool -L "$S/MacOS/Skydive"
```

Then search the dump for the quoted string. Line numbers are not given because they change with
every build.

---

## 1. Skydive, from the installed app

Everything in this part is a capability seen in the binary or the bundle, not observed behaviour.

### 1.1 What is in the bundle

- **One main program plus one small helper.** The main program is `MacOS/Skydive`, 18 MB.
  `SharedSupport/SkydiveHelper.app` is a second program, started at login by
  `Library/LaunchAgents/SkydiveHelper.plist` (label `com.openai.sky.dive.agent`, `RunAtLoad` true,
  one Mach service of the same name). Bundle.
- **The helper only keeps the keyboard shortcut.** It links only Foundation, AppKit, Carbon,
  CoreGraphics and Security (`otool -L`). Its strings are about shortcuts: `CarbonHotKey`,
  `SkydiveShortcutAgent`, `HelperLaunchIntent`. A setting text reads "When enabled, Skydive Helper
  keeps the shortcut after you quit." Binary.
- **Frameworks the main program links** (`otool -L`): ScreenCaptureKit, VideoToolbox, CoreMedia,
  CoreVideo, IOSurface, Metal, MetalKit, MetalPerformanceShaders, CoreImage, ImageIO, AVFoundation,
  AVFAudio, AudioToolbox, CoreAudio, Accelerate, IOKit, Carbon, ApplicationServices, CoreGraphics,
  AppKit, SwiftUI, QuartzCore, CoreText, Network, Security, CryptoKit, LocalAuthentication,
  ServiceManagement, ScriptingBridge, Intents, Contacts, WebKit, OSLog, and the bundled
  `Frameworks/LiveKitWebRTC.framework`.
- **Entitlements** (`codesign --entitlements`): an application group
  (`2DC432GLL2.com.openai.sky.Skydive`), Apple Events automation, and audio input. No sandbox
  entitlement is listed.
- **Usage texts** (`Info.plist`): microphone "Skydive uses your mic so you can control your Mac
  with your voice." and screen capture "Skydive looks at your screen to help you use your Mac."
- **Resources** (Bundle, `Resources/Skydive_Skydive.bundle/Contents/Resources/`): a model cursor
  image `CUACursor.tiff`, a launcher cursor, onboarding pictures and two short videos, two voice
  cue sounds `VoiceSounds/start.caf` and `end.caf`, and an audio file `DeadAir.m4a`. The folder
  `Shaders/` holds two Metal shaders; by their names (`BlossomSurface`, `DockMotionBlur`) they
  are for the app's own look, not for capture.
- **A second resource bundle**, `Package_SkyPermissions.bundle`, belongs to a permissions module
  (see 1.8).
- **Third-party code named in the bundle:** `Resources/LICENSES/Inkwash.txt` (MIT, an ink drawing
  library). The binary also contains SQLite, SwiftProtobuf, Statsig, a TOML parser and a
  MessagePack reader (their error strings are present).
- **Internal names.** The model service is called "Transceiver" or "TC". The app also names
  "Tinysky" (`com.openai.Tinysky`), "Codex Computer Use" and a "primary dot". Binary.

### 1.2 How the model's reply is read

- **One command per line.** "Start each command on its own line. release takes no arguments and
  clears all holds." Binary.
- **Commands run while the reply is still streaming.** The binary has a `streaming_parser`, a
  wire event `computer.commands`, per-command `command_id`, and "Command before typing
  completed." Binary. **Inference:** lines are executed as they arrive, not after the reply ends.
- **A failed line stops the rest of that reply.** "The rest of the affected reply was skipped. All
  held keys, modifiers, and mouse buttons were released." and "Rest of reply skipped. Held: …".
  Binary.
- **The model is told what happened with the next picture.** "Sending command feedback with the
  next picture." and "Earlier commands may already have taken effect. Use this picture to decide
  what to do next. Do not repeat those actions blindly." Binary.
- **Commands tied to an old picture are dropped.** "Skipped Skydive command: stale input context."
  and "Skipped command without a current display picture." Binary.
- **Coordinates are pixels of the picture the model saw.** "Coordinates are pixels in the image."
  and "Absolute mouse coordinates must be within the picture. Use + or - in move for relative
  offsets." Binary.
- **Two syntax generations exist.** A setting `commandSyntax` has the values `original`
  ("Original drawing instructions and line commands.") and `amended` ("Updated drawing
  instructions, glass annotations, and canvas windows."). Binary.

### 1.3 The action commands

The verb list below is the set of short strings that sit together in the binary's command tables:
`move click drag scroll press hold hotkey sleep wait stop hangup release inspect angle confirm
text key clear`. Where an error text defines the argument form, it is quoted. Where no error text
exists, the form is marked unknown.

| Verb | Argument form | Defining text in the binary |
|---|---|---|
| `move` | `X,Y [SPEED]`; `+`/`-` for relative | "Use move X,Y [SPEED]." "Use moveX,Y with two finite coordinates. Absolute coordinates must be within the picture." "Move speed must be finite and at least 1 desktop point per second." "Mouse move is too large. Use smaller steps." |
| `click` | button `left`, `right` or `middle`; a `clickCount` field exists | "Choose left, right, or middle for a mouse button." Fields `button`, `clickCount`. Full form unknown. |
| `drag` | made from hold, move, release | "For a straight drag, hold the mouse button, send one timed move to the destination such as `move X,Y …`, then release. Skydive interpolates the path. Use waypoints for curved drags." |
| `hold` | a key or the mouse button | "Mouse button is already held." "… is already held. Use release before tapping it." |
| `release` | none | "release takes no arguments and clears all holds." |
| `press` / `key` | a key name; a `pressMilliseconds` value exists | "… is unavailable in the current keyboard layout. Use text for literal text." |
| `hotkey` | a named system shortcut | "Unsupported Skydive hotkey." "Symbolic hotkeys are disabled. Enable them in Skydive Settings for the local Mac." "Use release before a symbolic hotkey when keys or mouse buttons are held." |
| `text` | literal text | "Use release before text when any keys or modifiers are held." "Oversized text command." |
| `scroll` | `DY` or `DY,DX`, whole pixels | "Use scrollDY or scrollDY,DX with integer pixels." |
| `sleep` | none, or `MILLISECONDS` | "Use sleep or sleepMILLISECONDS." "Duration must be a finite, non-negative number of milliseconds." |
| `wait` | `TIMESTAMP`, seconds on a monotonic clock | "Use wait TIMESTAMP with one finite, nonnegative monotonic reference timestamp in seconds." "The wait timestamp is too large." |
| `confirm` | `MILLISECONDS X,Y`, or `cancel` | "Use confirm MILLISECONDS X,Y with a positive duration." "Use confirm MILLISECONDS X,Y with absolute picture coordinates." "Use release before confirm." "The confirm command requires the local Mac." |
| `angle` | degrees, -360 to 360 | "Mouse angle must be between -360 and 360 degrees." "Mouse angle requires a local model cursor." |
| `inspect` | none | "inspect takes no arguments." Wire event `computer.inspect.started`; errors `inspection_pending`, `inspection_timeout`. |
| `clear` | none | "clear takes no arguments." Wire command `annotations.clear`. |
| `stop` | unknown | Appears in the verb table; a `legacyStop` case exists. |
| `hangup` | unknown | Appears in the verb table; a stop reason reads "Stopped by hangup". |

Notes on the table:

- **Spacing in the quoted forms.** Some texts print the verb and its argument joined
  ("scrollDY", "sleepMILLISECONDS", "moveX,Y"). Others print a space ("move X,Y [SPEED]",
  "confirm MILLISECONDS X,Y"). **Inference:** the joined ones lost a formatting character when the
  strings were dumped. We do not know which the model really writes.
- **Key names** seen together in the binary: `cmd`, `shift`, `option`, `alt`, `ctrl`, `control`,
  each with a `right_` form, `enter`, `return`, `f10` to `f12` (and so presumably the other
  function keys), `home`, `end`, `pageup`, `pagedown`, `delete`, `left`, `right`, `down`, `equal`,
  `minus`, `left_bracket`, `right_bracket`, `apostrophe`, `semicolon`, `backslash`, `comma`,
  `slash`, `period`, `grave`. Binary.
- **Symbolic hotkey names** seen together: `spotlight`, `spotlight_window`, `mission_control`,
  `show_desktop`, `application_windows`, `space_left`, `space_right`, `screenshot`,
  `screenshot_region`, `screenshot_to_clipboard`, `screenshot_region_to_clipboard`,
  `next_input_source`, `previous_input_source`, `character_viewer`, `look_up_word`, `focus_dock`,
  `focus_menu_bar`, `focus_toolbar`, `focus_status_items`, `focus_next_window`,
  `focus_application_window`, `focus_floating_window`, `focus_next_control`,
  `toggle_full_keyboard_access`, `toggle_dock_autohide`, `toggle_voice_over`, `toggle_zoom`,
  `zoom_in`, `zoom_out`, `toggle_zoom_smoothing`, `invert_screen`, `increase_contrast`,
  `decrease_contrast`. Binary. The app reads the user's real key for each from macOS
  (`_CopySymbolicHotKeys`, "Read symbolic hotkey … in System Settings … Keyboard Shortcuts.").
- **`wait` uses a clock the model is given.** The context the app sends with a picture has the
  lines "Date:", "Time:", "Monotonic time:", "Frame time:", "Round-trip time:", "Held modifiers:"
  and "Confirmed commands:". Binary. So the model can say "wait until this moment" instead of
  "sleep this long".
- **Sleeps can be shortened by time already spent.** The binary has `collapseSleep`,
  `sleepCredit`, `elapsedCredit`, a status line "Collapse sleep: " and the fragment "… ms covered
  by request/reply)". **Inference:** the time the model took to answer is subtracted from a sleep
  it asked for.
- **`launch` was not found as a command.** The brief listed it. In this build `launch` appears
  only as an identifier of the app's own start-up and of the helper. An app action does exist:
  the binary has an `appAction` case, "Expected a Skydive app command.", "Could not perform …"
  and "Ambiguous app identifier '…'. Multiple apps share this bundle identifier: …. Use an app name
  or full app path instead." Its verb is not visible.

### 1.4 The pause before a risky action

- **The model asks for it and sets its length.** `confirm MILLISECONDS X,Y` names a duration and
  the point of the click it guards. Binary.
- **The user can skip or cancel the wait.** "A review is pending. Click or press a key when ready,
  or use confirm cancel to dismiss it." The log reasons are "user pressed Tab to continue" and
  "review interval elapsed". A button text reads "Send approval for this action immediately".
  Binary.
- **The target can go away.** "The paused click target is no longer available." Binary.
- **It is separate from the server's safety check** (1.11). The binary's command list keeps
  `confirm` and `cancelConfirmation` apart from the events `computer.safety.started` and
  `computer.safety.finished`.

### 1.5 The drawing commands

Each drawing has an id so it can be changed or removed later. Colours are "a color name, #RRGGBB,
or #RRGGBBAA". Sizes are in picture pixels: "Drawing sizes use picture pixels, the same units as
click coordinates." Binary.

| Command | Form, as the binary's error text gives it |
|---|---|
| `line` | "line X1,Y1,X2,Y2 [COLOR] [stroke COLOR] [width N] [id NAME]; different endpoints inside the picture." |
| `circle` | "circle CX,CY,R [COLOR] [fill COLOR] [stroke COLOR] [width N] [id NAME]." |
| `arc` | "arc CX,CY,R,START,END [COLOR] [stroke COLOR] [width N] [id NAME]." |
| `polyline` | "polyline X1,Y1 X2,Y2 ... [COLOR] [stroke COLOR] [width N] [id NAME]; at least two different points." |
| `box` / `rect` | "… X1,Y1,X2,Y2 [COLOR] [fill COLOR] [stroke COLOR] [width N] [id NAME]; nonempty top-left to bottom-right inside the picture." The verb is filled in at run time; `box`, `rect` and `fill` are in the verb table. |
| `label` | "label X,Y [COLOR] [style STYLE \| size N] [font "NAME"] [emphasized] [id NAME] : TEXT." Styles: `largetitle`, `title1` to `title3`, `headline`, `callout`, `subheadline`, `footnote`, `caption1`, `caption2`. An SF Symbol can be placed in the text as `[[sf:name]]`. |
| `platter` | "platter X1,Y1,X2,Y2 [tint COLOR] [radius N] [id NAME]; nonempty corners, radius is nonnegative." A glass panel. |
| `canvas`, `canvas.list` | A separate window to draw in. "Canvas list exceeds 32 entries." Argument form unknown. |
| `clear` | Removes annotations. |

- **Freehand ink is a second, older set.** Tools `pen` to `pen7`, `eraser`, `selection`, `text1`
  and a background marker `bg`, with the actions `move`, `down`, `up`/`lift`, a speed `@1` to
  `@10000`, and `selection copy|cut|paste`. Defining texts: "Use text1 [COLOR] [SIZE] X,Y:TEXT.
  Only text1 accepts text.", "Use @1 to @10000 on pens, bg or erase.", "Use bg on [COLOR] or bg
  off for text backgrounds." Binary.
- **The model cannot see its own drawings by default.** "Ink appears only in the user's remote
  desktop window. It is invisible in your video." Binary. A setting "Let the model see Skydive"
  (`skydive.includeSkydiveUI`) turns the app's own windows on in the video.
- **Drawing over a control warns the model.** "Annotation changed. Check a fresh picture before
  clicking." Binary.
- **The user can remove a drawing.** "Erase this drawing", "Erase drawings in this window", "Use a
  plain left click to dismiss an annotation." and, when the user clears all, the model is told
  "User cleared desktop shapes, labels and ink. Tools reset. Start with absolute coordinates."
  Binary.

### 1.6 How input reaches macOS

- **Four methods are named.** An enum `RelativeMouseMethod` has the cases `cgEventPointerLock`,
  `cgEvent`, `ioHIDPostEvent` and `ioHIDManager`. The menu labels are "IOHIDPostEvent + HID
  Manager" and "CGEvent (Pointer Lock)". The setting is titled "Remote Pointer Event Method".
  Binary.
- **Keyboard events are made with CGEvent.** "macOS could not create a keyboard event." and
  "macOS could not create a mouse event." sit in `DesktopControl/DesktopInput.swift`. Binary.
- **The IOHID path needs Accessibility and can fail on position.** "Allow Skydive in System
  Settings … Privacy & Security … Accessibility to use IOHIDPostEvent." and "IOHID mouse position
  is out of range. Choose CGEvent in Settings … Developer … Model & Input." Binary.
- **Typing is by key events with a tiny delay.** "Text Event Delay: Delay after each text key-down
  and key-up event. The default is 0.25 ms, matching Sky. Set 0 for no typing delay." Binary.
  Characters the layout lacks go through a literal path ("Use text for literal characters.").
- **Password fields are handled on purpose.** The file `Skydive/SecureInputFocus.swift` has
  "Could not acquire keyboard focus for Secure Input: …" and "Could not create a keyboard event
  source for Secure Input." Binary. **Inference:** when macOS Secure Input is on, the app borrows
  keyboard focus to type.
- **The model's pointer can be separate from the user's.** A setting text reads "System Cursor
  lets Skydive take over the Mac pointer. The other styles keep your pointer parked while Skydive
  works." One choice is "System Cursor (Takeover)". Binary. Classes `ModelCursor`,
  `AgentCursorView` and `SharedControlCursorPanel` draw the other styles.
- **The app's own windows let clicks through.** `Skydive/PointerPassthrough.swift`, "Timed out
  making Skydive's windows click-through." Binary.
- **The app measures the user's pointer acceleration.** It reads `HIDPointerAccelerationMultiplier`
  and `IOHIDPointerAccelerator`. Binary. **Inference:** so relative moves land where intended.
- **Some targets are treated specially.** Next to a key `ComputerUseAllowForbiddenTargets` the
  binary lists bundle ids of password managers (Passwords, Keychain Access, 1Password, Bitwarden,
  Dashlane, LastPass, NordPass, Proton Pass), terminals (Terminal, iTerm2, Warp, kitty, WezTerm,
  Ghostty and others), browsers, and the system's authorisation dialogs
  (`com.apple.SecurityAgent`, `com.apple.LocalAuthenticationRemoteService`). It also holds the
  words for "Private Browsing" in many languages. Binary. **Inference:** these are places the app
  refuses or restricts by default. What exactly it does there is not visible.

### 1.7 Every timing and behaviour setting, by name

Stored names are the `UserDefaults` keys in the binary. Default values are mostly not in the
strings; where a text states one, it is given.

| Setting (label in the app) | Stored name | What the binary says about it |
|---|---|---|
| Cursor speed | `_cursorSpeed`; values `deliberate`, `balanced`, `fast` | "The Cursor speed preset at session start is …. Use move X,Y [SPEED]. Omit SPEED to use the current preset. Balanced and deliberate use … desktop points per second. Ordinary moves on a local capture target use logarithmic timing calibrated to those rates at 600 points. Fast moves immediately." The rates are filled in at run time. |
| Pointer Quiet Period | `skydive.pointerQuietPeriodMilliseconds` | "Extra time before clicks and drag starts can resume after you move the mouse." |
| Keyboard Quiet Period | `skydive.keyboardQuietPeriodMilliseconds` | "Extra time before keyboard commands, clicks, and drag starts can resume after key or modifier input." |
| Click Quiet Period | `skydive.clickQuietPeriodMilliseconds` | "Extra time before commands can resume after you click, drag, or scroll." |
| Text Event Delay | `skydive.textEventMilliseconds` | Default 0.25 ms (see 1.6). |
| Remote Pointer Event Method | `relativeMouseMethod` | See 1.6. |
| Symbolic hotkeys | `symbolicHotKeysEnabled` | Off blocks the `hotkey` command. |
| Stop continuations | `skydive.stopContinuations` | Status line "Stop continuations: ". Meaning not stated. |
| Collapse sleep | `collapseSleep` | See 1.3. |
| Capture Frame Rate | `skydive.displayFrameRate`, `_configuredFPSCap` | Choices "Fixed Frame Rate" and "Match Display (up to …". |
| Video quality | `skydive.remoteQuality` | "Video sent to the engine. 1.00 … uses the default quality; other values adjust it for the chosen size, FPS and codec." |
| Composite Cursor | `skydive.compositeVideoCursor` | "Draw an arrow at the Mac pointer position in the video sent to the model." |
| Let the model see Skydive | `skydive.includeSkydiveUI` | Off hides the app's windows from capture. |
| Display | `skydive.displayUUID`, `skydive.singleDisplay` | Which screen is captured. |
| Audio | `skydive.audioSampleRate`, `skydive.opusPacketMilliseconds`, `skydive.audioWindowSeconds`, `skydive.microphoneVolume` | Microphone encoding. |
| System audio | `skydive.sendSystemAudio`, `skydive.systemAudioVolume`, `skydive.saveSystemAudio` | The computer's own sound can be sent. |
| Model | `skydive.modelName`, `skydive.modelSpeed.…`, `skydive.reasoning`, `skydive.temperature`, `skydive.contextWindow`, `skydive.contextResetPercent`, `skydive.modelReplyTimeout` | Reasoning levels seen: `xlow`, `low`, `medium`, `high`, `2xhigh`, `3xhigh`. |
| Custom instructions | `skydive.systemPrompt` (**Inference:** the pairing of this key with this label is ours) | Sent as "User's custom instructions:". "Skydive application context exceeds the server's 32,768-byte limit. Try shortening your custom instructions." |
| Shortcuts | `skydive.shortcut`, `skydive.stopShortcut`, `skydive.launcherShortcut`, `skydive.nativeMicShortcut` | See 1.9. |
| Keep focus in Skydive | `skydive.virtualKeyboardInput` | "Type to Skydive while it controls your apps", "Typing stays in Skydive until you click elsewhere.", "Typing follows the active field." |
| Virtual Mouse Input (Experimental) | `skydive.virtualMouseInput` | "Capture mouse input with a separate virtual cursor while composing. Off by default; keyboard input is still captured." |
| Keep sessions active | `keepSessionWhenComposerHidden` | "Keep sessions active when the composer is hidden" |
| Composer Top Offset | `skydive.composerTopOffset` | "Distance below the menu bar or the display's top safe area. Defaults to 12 points." |
| Recordings | `skydive.saveVideo`, `skydive.videoFolder`, `skydive.recordingRotationMinutes`, `skydive.recordingTrailingSeconds`, `skydive.saveVoiceAudio` | "Save task recordings", "Saves a movie and a session log with prompts and actions." Local files; default folder `~/Documents/Skydive`. |
| Memory sizes | `skydive.notesPerTask`, `skydive.wordsPerNote`, `skydive.permanentMemoryWords`, `skydive.taskRetentionDays` | See 1.10. |
| Drawing | `skydive.rasterSpeedMultiplier`, `skydive.rasterSmoothingAmount`, `skydive.disabledInkTools`, `skydive.drawingDiagnosticsEnabled` | "Controls model drawing, erasing, selection, and drawing cursor travel." |
| Start-up | `skydive.startWithChatGPT`, `skydive.opensWithVoice` | |
| Developer | `skydive.showDeveloperSettings`, `skydive.showInputStatusHUD`, `skydive.transceiverTelemetry` | Most of the rows above sit under "Developer Settings". |

Two more behaviours the executor carries as options, with no user label: `keepMouseBelowMenuBar`
and `avoidDock`. Binary.

### 1.8 Setup and permissions

- **Steps, in the binary's own order:** `welcome`, `permissions`, `account`, `microphone`, then
  practice exercises, then `finish`. Binary.
- **Welcome text:** "Welcome to Skydive", "Control your computer at the speed of thought, just by
  speaking or typing." Binary.
- **Two permissions are required, one is optional.** "Let Skydive see your screen while it is
  working." (Screen Recording), "Let Skydive click and type when you ask." (Accessibility),
  "Allow both in System Settings to use your Mac with Skydive." Microphone can be skipped:
  "Continue without voice". Binary.
- **A guide walks the user through System Settings.** The module `SkyPermissions` opens the
  right pane (`x-apple.systempreferences:com.apple.preference.security?Privacy_…`), shows a
  floating panel with an arrow, and lets the user drag the app's icon into the list
  (`waitForUserToDragAppToSystemSettings()`, "… into the list above"). Binary. The same module can
  also guide Full Disk Access; nothing shows Skydive asking for it.
- **The newer permission name is handled.** "Device Control and Data Access" and
  `kTCCServiceAccessibilityPerTarget` are in the binary beside "Accessibility". Binary.
- **Screen Recording needs a restart, and the app does it itself.** It relaunches with
  `--skydive-after-tcc-restart` and stores `skydive.pendingScreenPermissionRestart`. Binary.
- **Account.** "Sign in with ChatGPT", "Skydive uses your ChatGPT account to check access.",
  "Continue in your browser. This window will update when you're signed in." Binary.
- **Shortcut.** "Use this shortcut for Skydive?" "Skydive will return the shortcut when you quit,
  change it, or clear it." The app notices a clash with Spotlight, the input-source switch,
  Raycast and Claude Desktop (`skydive.borrowedSpotlightShortcut`, `raycastGlobalHotkey`,
  `Library/Application Support/Claude/claude_desktop_config.json`, `quickEntryShortcut`). Binary.
- **Practice tasks.** Seven exercises with fake apps: `video_search`, `flyer_annotate`,
  `expense_form`, `schedule_meeting`, `podcast_trim`, `readable_poster`, `remove_duplicates`.
  Example prompts: "Fill out the expense form", "Trim the silence and save", "Mark up all the
  issues on this flyer". Binary.
- **Reset.** "Reset onboarding and macOS permissions?" runs `tccutil reset All` for the app's own
  bundle id. Binary.

### 1.9 Stop and takeover

- **Ways to stop,** by the binary's stop reasons: "Escape pressed twice", "Stop shortcut pressed",
  "Stopped from the menu", "Stopped from the Dock", "Stopped from composer", "Stopped by hangup"
  (the model ends it). A label reads "Command Shift Period to stop". Binary.
- **Escape is watched system-wide and passed on.** `escapeHotKey`, "Could not forward Escape to
  the focused app." Binary.
- **Stopping releases everything held.** "Could not clear held keys and mouse buttons: …",
  "clearing held keys and flags". Binary.
- **The user's own input wins.** A physical input monitor (`Skydive/PhysicalInputMonitor.swift`,
  "Allow Skydive in Accessibility to monitor keyboard input.") feeds an `InputGuard` and a
  `UserInputConflict` type. The result for a command is "Blocked or interrupted by user input."
  The server is told with `computer.input.nack` ("NACK user-input scope=…"). Binary.
- **Commands resume after a quiet period.** See the three quiet periods in 1.7.
- **A new instruction interrupts running commands.** "Commands interrupted for launcher
  steering." and a counter `steering_interruption_count`. Binary.
- **After an interruption the model is told to look again.** "Continue the unfinished tasks
  silently using the new picture. The display changed, and earlier actions may already have taken
  effect. Verify their effects before repeating an action and use only current coordinates."
  Binary.
- **A crash or quit pauses the task.** "This task was automatically paused because the app
  crashed. Resume this task on user request." and the same for "the user quit the app". Binary.

### 1.10 Memory, tasks and notes

- **Three local SQLite stores.** The binary carries their full schemas. One holds what the model
  was sent and what it answered (`context_inputs`, `context_items`, `history_entries`,
  `history_assistant_chunks`). One holds tasks and notes (`tasks`, `note_files`). One is the
  account's "primary" store of tasks, files and history items (`tasks`, `files`, `history_items`,
  `history_blobs`). All use `PRAGMA journal_mode=WAL`. Binary.
- **Tasks have states and can queue.** States seen: `active`, `inactive`, `queued`, `paused`,
  `done`. The model's task commands are `task.activate`, `task.dismiss` and `task.finish`. An
  instruction to the model reads "Work on the queued tasks in priority order. Activate a task to
  work on it, or stop it if no work remains." Binary.
- **The server owns tasks in the current protocol.** "Skydive v1 manages tasks on the server."
  beside "This connection uses legacy tasks." Binary.
- **Notes are small text files in a virtual folder.** "Use a VFS path such as notes.md or
  task1/notes.md." The seeded files are `preferences.md` and `memory.md`. Notes are edited with a
  patch format: "Enclose the patch in *** Begin Patch and *** End Patch." with "*** Update File:"
  and "*** Delete File:". Binary.
- **Notes are limited in number and size.** "Clear a note before adding another. This task can
  hold …", "Each note can hold at most …", "Permanent memory can hold at most …". The numbers come
  from the settings in 1.7. Binary.
- **There is a permanent memory per account.** "Sign in to use permanent memory.", "Clear
  permanent memory?", "Reset Skydive's memory?" with "This permanently deletes shared notes,
  completed tasks, and session history for this account on this Mac. Unfinished tasks and items
  still in use are kept." Binary.
- **History can be searched by the model.** Query errors: "Supply search text after --.", "Use an
  ISO date, ISO timestamp, window ID, item ID, or task ID.", "Use an integer of at least 1 for
  limit." Binary.
- **Stored history is encrypted and expires.** Columns `ciphertext`, `sealed`, `expires_at`;
  fields `retention_days`; item kinds `user_text`, `assistant_text`, `reasoning`, `command`,
  `command_result`, `observation`, `image_header`, `system_prompt`; media types `image/jpeg` and
  `audio/wav`, each blob at most 8 MiB. Binary. So some pictures and audio can be kept locally as
  history attachments. Whether an ordinary session does so is not visible.
- **Context is compacted.** `compaction_count`, `skydive.contextResetPercent`, "Unknown spoken
  request v…. Use its numeric ID after compaction." Binary.
- **Input statistics are kept locally.** `Library/Application Support/LocalInputStatistics/
  activity.sqlite3` counts `clicks`, `scrolls`, `keyPresses`, `characters`, `millimeters` and
  `activeSeconds` per hour. Binary.

### 1.11 What it sends over WebRTC, as far as the binary shows

- **Endpoint.** `https+skydive-v1://chatgpt.com/realtime/sd`, with a header `X-Skydive-Preview`
  and user agent `Skydive/1.0 (macOS) SkydiveEvents/1`. Binary.
- **Media.** One video track and one audio track. "Cannot negotiate Opus and H.264." and "Skydive
  audio requires 48 kHz stereo PCM." Binary. Codec tags `avc1`, `avc3`, `hvc1`, `hev1` are
  present; H.265 is named only for the remote-screen feature below.
- **Video is the screen, encoded on the Mac.** `SkydiveTransceiver.ExternalScreenEncoderFactory`,
  `Skydive.PrepareH264`, SDP keys `profile-level-id` and `packetization-mode`, "Local video
  encoding cannot keep up. Choose a lower FPS." Binary. VideoToolbox is linked (1.1).
- **Capture is ScreenCaptureKit.** "ScreenCaptureKit could not identify Skydive to hide its
  windows." Binary.
- **Several displays become one picture.** `MultiDisplayComposition`, and text sent to the model:
  "Display IDs in thumbnail order (left,top,right,bottom in desktop points):", "The large view
  follows the mouse by default. The red thumbnail outline marks the mouse's display." and
  "Thumbnails may be stale or gray. Click a thumbnail (moveX,Y then click) to peek." Binary.
- **Events travel on a data channel as JSON.** "The Transceiver data channel closed.", "Skydive
  event exceeds 65,536 bytes.", "Skydive event contains invalid JSON." Binary.
- **Event names seen:** `session.created`, `computer.commands`, `computer.command.results`,
  `computer.label.updated`, `computer.safety.started`, `computer.safety.finished`,
  `computer.inspect.started`, `computer.input.nack`, `input.text.append`, `tool.result.submit`,
  `telemetry.report`, `memory.history.request`, `memory.history.page`,
  `memory.attachment.request`, `memory.attachment.chunk`, `annotations.clear`, and
  `{"type":"audio_clear"}`. Binary.
- **Typed text is appended as it is typed.** `input.text.append`, a remote flag
  `skydive-instant-typing`, and `beginsTyping`. Binary. **Inference:** the model can start on a
  typed request before Return.
- **Size limits.** Typed input 1 to 8192 UTF-8 bytes; application context 32,768 bytes; one event
  65,536 bytes; the WebRTC offer 10 MiB; the task snapshot 7 MiB. Binary.
- **Back-pressure is explicit.** "The model has fallen too far behind the video. Disconnect and
  reconnect.", "TC has not consumed 30 seconds of microphone audio. Reconnect to continue.",
  "Remote video exceeded the model queue." Binary.
- **WebRTC is tuned for screen share.** One field-trial string enables
  `WebRTC-ProbingScreenshareBwe`, `WebRTC-Pacer-PadInSilence` and `WebRTC-ForceDtls13`. Binary.
- **The connection can be reserved ahead.** "Skydive WebRTC reservation v1", "Used the reserved
  WebRTC answer.", table `rtc_reservation`. Binary. **Inference:** the app prepares a connection
  before the user asks, to cut start-up time.
- **The server's safety check is visible to the client.** Outcomes `allowed`, `blocked`,
  `cancelled`, `unavailable`; a `check_id` and `client_wait_ms`; user-facing texts "Checking this
  action for safety", "Action blocked by auto-review", "Task stopped for safety". Binary.
- **A second backend type exists.** Session backends are named `DRIVER`, `TRANSCEIVER_NATIVE`
  and `TRANSCEIVER_APP`; there is a JPEG path ("JPEG encoder could not encode the screen.") and an
  "engine" list under "Developer … Connections". Binary. **Inference:** developers can point the
  app at other model back ends, some of which take still pictures.
- **A remote-Mac feature exists.** "Skydive RemoteScreen v2", pairing codes, "The remote supports
  H.264 or H.265." Binary. It is a developer feature and outside what FlyHigh needs.
- **Other network use.** Access check and usage at `chatgpt.com/backend-api/…`, analytics to
  `chatgpt.com/ces/v1/rgstr`, feature flags through Statsig (`ab.chatgpt.com`), feedback to
  `…/conversation/voice/skydive/feedback/complete` with the note "No video or audio is attached to
  the feedback." Binary.

### 1.12 The telemetry clocks

| Name | Where | Our reading |
|---|---|---|
| `capture_to_ready_ms` | per command | From the capture of the frame the model acted on until the command was ready to run. |
| `ready_to_start_ms` | per command | From ready until the first input event was posted. This is where quiet periods and the safety wait would show. |
| `execution_ms` | per command | How long the command took to run. |
| `capture_to_first_accepted_token_ms`, `prompt_send_to_first_accepted_token_ms` | per reply | From frame capture, or from sending the prompt, to the first token the client accepted. |
| `firstTokenMilliseconds` / `send_to_first_token_ms` | per frame | Time to first token. Shown as "Engine TTFT". |
| `frameMilliseconds`, `received_to_completed_ms`, `injected_to_completed_ms` | per frame | Time the model spent on one frame. |
| `speculativeMilliseconds`, `speculation_step_count`, `extra_accepted_token_count` | per session | Work the model did ahead of confirmation. See the note below. |
| `wait_to_inject_ms`, `input_prepare_ms`, `video_queue_to_send_ms`, `polling_for_input_frame_ms` | per frame | Server-side queueing of a frame, reported back to the client. |
| `decodeMilliseconds` / `time_to_decode_ms` | per reply | Token decode time. Shown as "Engine TBT". |
| `offer_to_data_channel_open_ms`, `data_channel_open_to_session_created_ms`, `offer_to_ready_ms` | per connection | Start-up. |
| `submit_to_first_frame_ms`, `submit_to_first_action_ms`, `speech_to_first_frame_ms`, `speech_to_first_action_ms` | per request | The user-facing numbers: from sending text, or from speech, to the first action. |
| `rttMilliseconds`, `jitterMilliseconds`, `packetSendDelayMilliseconds`, `availableOutgoingBitsPerSecond`, `videoFramesPerSecond` | network | From WebRTC statistics. |
| `display_to_reply_ms_sum`, `frame_submission_to_reply_ms_sum`, `network_round_trip_ms_sum` | per session | Sums for averages. |

All names are in the binary. The readings in the right-hand column are **Inference** from the
names and from the labels in the app's "Connection Log" window ("Capture … ready", "Ready …
start", "Execution", "Submit … first ready").

**Note on speculation. Inference:** the names `proposals`, `timedProposals`, `observedSpeculation`
and `speculativeMilliseconds`, with the announcement's remark that Skydive "will often start
working on the first step of a task while you're still describing the full request"
(https://openai.com/index/meet-skydive), suggest the model proposes actions before the request is
complete and the client counts which proposals were accepted.

Frame timestamps are carried in NTP time (`input_video_capture_ntp_ms`, `observed_at_ntp_ms`), so
the client and the server can measure the same interval. Binary.

---

## 2. Skydive, from OpenAI's own pages

Sources, all read on 17 December 2026:

- **Announcement:** https://openai.com/index/meet-skydive (dated 14 December 2026)
- **Help Center:** https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac
- **ChatGPT docs:** https://learn.chatgpt.com/docs/features/skydive
- **System card:** https://deploymentsafety.openai.com/gpt-6-1-terra/skydive (the card is dated
  26 October 2026; its change log says the Skydive appendix was added on 14 December 2026)

### 2.1 Speed claims, and what each one measures

| Claim | What is measured | Compared with | Source |
|---|---|---|---|
| "over 10× faster" | Not defined at the headline; it links to the two figures below | ChatGPT's existing computer use | Announcement, first paragraph; System card 10.1 says "over 10x faster than prior computer use capabilities" |
| 17× faster (Default), 26× faster (Fastest) | Response time: "how quickly the model can see new information and click based on what it sees" | The same model, GPT-6.1 Terra, on the Fast tier in existing ChatGPT computer use | Announcement, "A new era of computing" |
| "over 5× faster" | Whole-task time on OSWorld 2.1: about 2 minutes per task against 11 minutes | The same model in existing ChatGPT computer use | Announcement, same section |
| Accuracy "similar" | OSWorld 2.1 success | The same model in existing computer use | Announcement, same section |
| Median human time 1.6 hours per task | OSWorld 2.1 | For context only | Announcement, same section |

So the large numbers are about one see-then-click step, and the whole-task gain is about 5×. The
announcement gives the reason itself: "Skydive still has to wait for apps and websites to respond
just as you do." (Announcement, "Limitations").

### 2.2 How OpenAI says it works

- **Live video, not screenshots.** Earlier computer use looped: ask for a screenshot, act, ask
  again. Skydive "sends a live video feed of the entire desktop so the model can see the screen
  continuously, including while actions are running." Announcement, "How we built this".
- **Audio goes straight in.** "your voice goes straight into the model as a stream of audio
  tokens." Announcement, same section.
- **The model knows time passes.** The updates "grant the model understanding of the passage of
  time". Announcement, same section. This matches the `wait TIMESTAMP` command (1.3).
- **It can start before you finish.** Announcement, "How Skydive works"; Help Center, "Overview";
  ChatGPT docs, opening.
- **The model is GPT-6.1 Terra.** System card 10.1.
- **Two model speeds.** Default for everyone; Fastest only on Pro 500. Help Center, "Model speed".
- **It answers on screen.** Text, drawings and annotations on an overlay; the user can ask to
  change the colour of the text or its background. Announcement, "How Skydive works".

### 2.3 The two-stage safety check

- **Two tiers, in line.** "We created new first-tier probes for each system, which were designed
  to run faster and more efficiently. The probes escalate flagged content or actions to a new
  second tier reasoning system". System card 10.4.2.
- **It runs before the action.** "The safeguards run synchronously for all users at the speed of
  Skydive, so monitors can intervene before a potentially harmful response or action proceeds."
  System card 10.4.2.
- **What it watches:** biological and cybersecurity misuse, misalignment, and "auto-review" of
  risky computer-use actions. System card 10.4 and 10.4.2.
- **Measured recall** (System card, Table 15):

  | Tier | Category | Skydive safeguard | Existing safeguard |
  |---|---|---:|---:|
  | First | Biological | 90.3% | 94.6% |
  | First | Cybersecurity | 90.2% | 90.6% |
  | First | Misalignment | 82.1% | 80.7% |
  | First | Auto-review | 95.2% | n/a |
  | Second | Biological risk | 95.3% | 80.0% |
  | Second | Cybersecurity | 90.3% | 77.3% |
  | Second | Misalignment | 99.6% | 99.5% |
  | Second | Auto-review | 98.8% | not run |

- **A separate, user-facing pause.** Skydive "will also ask for your review and pause for a few
  seconds before taking certain actions, like sending a message or permanently deleting files."
  Announcement, "A faster safety stack". This is the `confirm` command of 1.4.
- **Red teaming.** Eighteen people, about 400 hours, 31 findings; of 24 retested after fixes, 6
  reproduced, 2 partly, 16 not. System card 10.5.2, Tables 16 and 17. Automated testing produced
  4,598 candidate attacks over six campaigns. System card 10.5.1.

### 2.4 What is retained

- **No screen pictures, video or microphone audio.** "we don't save images or video of your screen
  or audio from your microphone during use of the Skydive app for any reason." Announcement,
  "A faster safety stack". Help Center, last section: "We do not retain any video or audio data
  from the Skydive app, and we do not train on any data from the Skydive app."
- **Text may be kept when a check flags something.** "We may retain a transcript of what was
  prompted or said to Skydive, a text-based summary of what was on screen, and a record of
  Skydive's actions if our safety checks flag a concern." Announcement, same section.
- **Chats it opens follow the usual rules.** "If the Skydive app opens a chat in ChatGPT or Codex,
  that conversation is still subject to the same training settings as regular ChatGPT." Help
  Center, last section.

### 2.5 Limits

- **Platform.** macOS 26 or later, inside the ChatGPT desktop app. Help Center, "Availability".
- **Plans.** Pro 100, Pro 200 and Pro 500 outside the EEA, the United Kingdom and Switzerland;
  Business Premium everywhere. Not Plus, not Business Standard. Help Center, "Availability".
- **Time, if the whole allowance went to Skydive:** Pro 100 5 hours a week; Pro 200 10; Pro 500
  25 at Default or 2.7 at Fastest; Business Premium 5. Announcement, "How Skydive works".
- **Listening counts.** "Background listening counts even when you're not speaking." Help Center,
  "Before you start".
- **Credits.** 50 credits a minute at Default, charged by the second; the example gives 250
  credits for 5 minutes at Default and 2,500 at Fastest. Help Center, "What happens when I use up
  my allowance?".
- **A pause at half the allowance.** At 50% of the 5-hour or weekly allowance Skydive pauses and
  asks. Help Center, "When does Skydive pause?".
- **Apps set the real pace.** Announcement, "Limitations".

### 2.6 Where OpenAI's sources disagree

| Topic | One source says | Another says |
|---|---|---|
| How much faster | "over 10× faster" (Announcement, opening; System card 10.1) | 17× and 26× for response time, "over 5×" for whole tasks (Announcement, "A new era of computing") |
| Taking over | "Skydive will always prioritize user inputs over agent inputs, so you can take control at any time by moving your mouse." (Announcement) | "Moving your mouse or typing can pause Skydive, but some actions may continue. When you stop moving your mouse, Skydive may take control of the pointer again." (Help Center, "Take over or stop a task") |
| The shortcut during a session | It can "stop and exit Skydive immediately" (Announcement, "How Skydive works") | "To minimize it, press your shortcut again" and "**X** only minimizes Skydive." (Help Center) |
| Name and place of the speed setting | "Action speed" with Deliberate, Balanced, Fast, in "Skydive settings" (Help Center) | "Mouse speed" under "Settings → Integrations → Skydive" (ChatGPT docs); "mouse speed" (Announcement). The binary calls it "Cursor speed" (1.7). |
| Which app gets the permissions | "Look for **Skydive** in the list of apps" (Help Center, "Set up Skydive") | "allow ChatGPT to record your screen and control your Mac" (ChatGPT docs, "Get started") |
| How to stop listening | "select the microphone icon to mute it" (Help Center) | "Select the **waveform** to stop listening." (ChatGPT docs) |
| What is stored | "never stored or retained" for images, video and audio (Announcement, "How we built this") | The same page allows a text transcript, a text summary of the screen and an action record when a check flags a concern. Not a contradiction, but the short sentence is wider than the long one. |

One more gap, between the pages and the binary: the pages speak only of OpenAI's servers. The
binary can also save a movie and a session log on the user's own Mac when "Save task recordings"
is on (1.7), and keeps history locally (1.10).

---

## 3. The public model options for FlyHigh

Read on 17 December 2026 from each vendor's current documentation.

### 3.1 The plain answer first

**No public API offers what Skydive uses.** Skydive sends continuous screen video and audio and
gets a stream of text commands back with low delay (2.2). On 17 December 2026 the public
documentation says:

- GPT-6.1 Terra takes text and images. Audio and video are listed as unsupported, and it is not
  offered on the Realtime or Live endpoints.
  (https://developers.openai.com/api/docs/models/gpt-6.1-terra)
- OpenAI's voice models take audio, and one of them still images. None takes video, and none is
  Terra. (3.3)
- Gemini Live Duplex takes continuous audio and video, but the video is 1 frame per second and
  the output is speech; actions come as function calls from a background model. (3.4)
- Anthropic's computer use is a request-and-screenshot loop. (3.5)

So FlyHigh has to build the stream itself: capture, choose frames, send them, and execute a text
reply line by line.

### 3.2 OpenAI GPT-6.1 Terra on the Responses API

| Item | Value | Source |
|---|---|---|
| Model id | `gpt-6.1-terra` | https://developers.openai.com/api/docs/models/gpt-6.1-terra |
| Endpoint | `v1/responses` (also Chat Completions and Batch). "Tool calling requires the Responses API." | same |
| Input | text, image | same |
| Output | text | same |
| Not supported | audio, video; Realtime; Live | same |
| Frame rate | No such idea. Each image is part of a request. | same |
| Streaming | yes | same, "Supported features" |
| Tool calling | function calling, and the built-in `computer_use` tool among others | same, "Supported tools" |
| Context | 1,050,000 tokens; at most 922,000 in, 128,000 out | same |
| Reasoning effort | `none`, `low`, `medium` (default), `high`, `xhigh`, `max` | same |
| Price, Standard | $1 per 1M input, $0.05 cached input, $5 per 1M output | same, "Pricing" |
| Price, Fast mode | 2× Standard: $2 input, $10 output per 1M | same ("Fast mode prices are 2x Standard"); https://developers.openai.com/api/docs/pricing |
| Long prompts | Above 272K input tokens: 2× input, 1.5× output for the whole request | same |

- **Fast mode** is `service_tier: "fast"` on the request. It was called Priority processing until
  30 July 2026, and `"priority"` still works. It promises no latency figure for this model
  family: the guide says to measure it, and that a burst can be downgraded to Standard, shown as
  `service_tier: "default"` in the response.
  (https://developers.openai.com/api/docs/guides/fast-mode)
- **The computer use tool** is `tools: [{ "type": "computer" }]`. The model returns a
  `computer_call` with an ordered `actions` array, for example a click then a type. The actions
  are `click`, `double_click`, `drag`, `move`, `scroll`, `keypress`, `type`, `wait` and
  `screenshot`. The app runs them, then sends back a `computer_call_output` holding a screenshot,
  with `previous_response_id` to continue.
  (https://developers.openai.com/api/docs/guides/tools-computer-use, "Execute the requested
  actions" and "Return the screenshot")
- **That tool is a turn loop.** One screenshot comes back per call. It is the design the
  announcement describes as the old one (2.2).
- **A separate fee for the computer tool:** the model page says tool-specific fees can apply and
  points to the pricing page. The pricing page read on 17 December 2026 has no row for the
  computer tool. Not checked further.

### 3.3 OpenAI GPT-Live and Realtime

| Item | GPT-Live-1.1 | GPT-Realtime-2.1 | GPT-Realtime-2.1 mini |
|---|---|---|---|
| Endpoint | `v1/live/sessions` | `v1/realtime` | `v1/realtime` |
| Input | audio, text | text, audio, image | text, audio, image |
| Output | audio, text | text, audio | text, audio |
| Video in | no | no | no |
| Tool calling | function calling; work is handed to a separate backend model ("delegation") | function calling; can also answer in streamed text instead of speech | the same |
| Price | $0.05 a minute active, $0.02 standby, plus the backend model | text $4 in / $24 out, audio $32 in / $64 out, image $5 in, per 1M tokens | text $0.60 / $2.40, audio $10 / $20, image $0.80, per 1M tokens |

Sources: https://developers.openai.com/api/docs/models/gpt-live-1.1,
https://developers.openai.com/api/docs/models/gpt-realtime-2.1,
https://developers.openai.com/api/docs/models/gpt-realtime-2.1-mini,
https://developers.openai.com/api/docs/guides/live.

- **GPT-Live is audio and text only.** It listens while it speaks, and passes tasks to a backend
  model that the app chooses. It sees nothing.
- **Correction to the brief.** The brief said the Realtime models are audio only. Their model
  pages list image input as well. They still take no video, and they are not Terra.
- **Frame rate:** not stated for image input on these pages: a picture is one item of the
  conversation, not a stream.
- **Read again for the always-listening engine (FLY-20):** transport, formats, turn ending,
  session length, prices and what FlyHigh builds on are in `live-services.md`. The Realtime
  models can answer in text (`output_modalities: ["text"]`), which the first reading missed.

### 3.4 Gemini Live

| Item | Gemini Live Duplex 1 | Gemini Live 1 |
|---|---|---|
| Model id | `gemini-live-duplex-1` | `gemini-live-1` |
| Status | Released on `v1beta` | Stable |
| API | Live Interactions only: WebRTC `/v1beta/interactions/{id}:webrtc`, or WebSocket `wss://generativelanguage.googleapis.com/v1beta/interactions/live` | Live Interactions, and `BidiGenerateContent` over WebSocket |
| Input | Continuous audio (16 kHz PCM or Opus) and video (1 FPS JPEG or a WebRTC track). No text during a session. | Text, images, audio, video |
| Output | Speech (24 kHz) and transcripts | Speech and text transcripts |
| Video rate | About 1 FPS, fixed resolution | JPEG at 1 FPS or less |
| Tool calling | Yes, asynchronous: "A background Gemini reasoning model runs in parallel to execute tool calls" | Yes |
| Price | $0.09 a minute audio, $0.105 a minute with video, billed by the second; thinking $1.50 in / $7.50 out per 1M tokens | Text $0.75 in / $4.50 out; audio $3.00 in / $12.00 out; image or video $1.00 in, per 1M tokens |
| Free tier | Yes | Yes |

Sources: https://ai.google.dev/gemini-api/docs/live-api (now served from
https://aistudio.google.com/docs/live-api),
https://aistudio.google.com/docs/models/gemini-live-duplex-1,
https://aistudio.google.com/docs/live-api/duplex,
https://aistudio.google.com/docs/models/gemini-live-1.

What the Duplex pages say that matters for FlyHigh:

- **It sees one frame a second.** "Video is processed at approximately 1 FPS with fixed
  resolution, which can limit tracking of rapid motion or fine details (small text, dense
  diagrams, or cluttered screens)". (Duplex guide, "Current limitations"). For screen share the
  guide advises up to 1280 px on the longest edge.
- **It answers in speech, not text.** Commands for the hands would have to come as function
  calls. The guide warns that "declared tools may occasionally be delayed or skipped" and that
  tools should return in under 15 to 20 seconds. (Duplex guide, "Background reasoning and async
  tools")
- **It takes no typed text during a session.** "Mid-session discrete text turns, static files,
  and URIs are not supported." (Duplex model page)
- **It is not for always-on use.** "Don't use it in always-on applications". Concurrent sessions
  are capped at 1, 10, 25 or 50 by tier. (Duplex model page; Live API overview table)
- **It is tuned for English.** (Duplex model page, "Language")
- **Sessions end when idle.** A 60-second idle timeout; over WebSocket the client must send
  silence every 100 to 500 ms to keep it alive; a session lasts at most 24 hours. (Duplex model
  page)

The overview also lists `gemini-4-live` (stable, `BidiGenerateContent` only), and two audio-only
models, `gemini-4-live-translate` and `gemini-transcribe-live-1`. Their prices were not read.

### 3.5 Anthropic computer use with Claude Haiku

| Item | Value | Source |
|---|---|---|
| Model id | `claude-haiku-5-5` | https://platform.claude.com/docs/en/about-claude/models/overview |
| Endpoint | Messages API, `https://api.anthropic.com/v1/messages` | https://platform.claude.com/docs/en/agents-and-tools/tool-use/computer-use-tool |
| Tool | `{"type": "computer_toolset_20260801"}` in `tools`; no beta header | same |
| Input | Text, and screenshots returned as images | same |
| Output | Text and `tool_use` blocks | same |
| Frame rate | None. A screenshot is taken when the model asks for one. | same, "How computer use works" |
| Actions | 17 member tools: `screenshot`, `zoom`, `left_click`, `right_click`, `middle_click`, `double_click`, `triple_click`, `left_click_drag`, `mouse_move`, `left_mouse_down`, `left_mouse_up`, `cursor_position`, `scroll`, `type`, `key`, `hold_key`, `wait` | same, "Available actions" |
| Several actions per turn | Yes, a "batch action". Run in order, stop at the first failure, answer the rest with a fixed halt text. | same, "Batch actions" |
| Screenshot size | The app must resize; the API rejects an oversized image. Coordinates are in the pixels of the screenshot sent. | same, "Size screenshots to fit image limits" |
| Price | $0.10 per 1M input and $0.50 per 1M output for prompts up to 100,000 tokens; $0.50 and $2.50 above that | https://platform.claude.com/docs/en/about-claude/pricing |
| Speed | Listed as "Fastest" of the current models, with no figure | models overview, "Comparative latency" |

- **The same stop-on-failure rule as Skydive.** Anthropic's batch rule and Skydive's "rest of
  reply skipped" (1.2) are the same idea, reached separately.
- **Prompt-injection checks run on what the tool returns.** The page says classifiers scan
  screenshots and steer the model to check with the user. (same page, "Security considerations")

### 3.6 Side by side

| | Continuous video in | Audio in | Typed text in | Commands out as | Stated video rate |
|---|---|---|---|---|---|
| Skydive (not public) | yes | yes | yes | text lines, streamed | not published |
| GPT-6.1 Terra, Responses | no, images per request | no | yes | streamed text, or `computer_call` | none |
| GPT-Live-1.1 | no | yes | yes | speech; tasks to a backend | none |
| GPT-Realtime-2.1 | no, still images | yes | yes | streamed text, or speech with function calls | not stated |
| Gemini Live Duplex 1 | yes | yes | no | function calls from a background model | about 1 FPS |
| Gemini Live 1 | yes | yes | yes | function calls; it can only speak | 1 FPS or less |
| Claude Haiku 5.5 | no, screenshots | no | yes | `tool_use` blocks | none |

---

## 4. Freefall

Repository: https://github.com/walidboulanouar/freefall. Read through the GitHub API and raw
files at commit `8fc22dd` on 17 December 2026. It was not cloned into this repository. It changes
quickly: it was pushed to on the day it was read. Version 0.3.0 (`pyproject.toml:7`).

### 4.1 How it is put together

- **Two processes.** A Swift app captures and acts. A Python program, the "brain", plans.
  `app/Sources/FreefallClient/BrainProcess.swift:5` says the app "Starts the local brain when
  nothing listens on the brain port".
- **They talk over a local WebSocket.** "One WebSocket per session at
  `ws://127.0.0.1:8765/v1/session`" (`protocol/README.md:4`). Screen frames cross it as binary
  messages "with a 13-byte header" (`protocol/README.md:6`).
- **Python 3.11 or later** with the `websockets` package (`pyproject.toml:11`, `:58`).
- **Hearing, planning and judging are three separate hosted calls by default:** speech to text
  `openai:gpt-4o-mini-transcribe` (`src/freefall/config.py:255`), the planner
  `openrouter:anthropic/claude-haiku-5.5` (`config.py:188`), and a "decider"
  `openai:gpt-6-luna` (`config.py:189`).

### 4.2 Latency budget of one spoken request

Hands-free voice, default settings, a request that ends in one click on a point of the screen.
Waits are in the order they happen. "Bound" is the most the code will wait; the typical figure is
Freefall's own.

| # | Step | Wait | File and constant |
|---|---|---|---|
| 1 | Decide that speech has ended | 500 ms of silence. With steady background noise, 750 ms. | `src/freefall/audio/vad.py:46` `hangover_ms = 500`; `:47` `noise_escape_ms = 750` |
| 2 | Turn the speech into text | One hosted request. HTTP timeout 30 s. A head start begins after a 250 ms pause. | `config.py:255`; `src/freefall/audio/stt.py:155`; `src/freefall/audio/early.py:87` `pause_ms = 250` |
| 3 | Have a frame | The screen is captured at 4 frames a second at most, so the newest frame can be 250 ms old. The run waits up to 5 s for a first frame. | `app/Sources/FreefallClient/Capture.swift:37` `maxFPS = 4`, `:212`; `config.py:194` `fps = 4.0`; `src/freefall/brain/loop.py:2314` |
| 4 | Encode the frame | JPEG, quality 0.7, made on the CPU through Core Image and ImageIO, longest edge 1280. Then sent over the WebSocket. | `Capture.swift:39`, `:714`-`:723` (`CGImageDestination…`); `config.py:193` `max_edge = 1280`, `:195` |
| 5 | Wait for the list of on-screen elements for that frame | Sent by the app just after the frame. | `loop.py:1714` |
| 6 | "This" or "that" in the request | One extra decider call to pick the element under the cursor. | `loop.py:602`-`:623` |
| 7 | The planner's reply | One hosted, streamed request with one frame. Lines are parsed as they arrive. At most 600 output tokens. | `config.py:209` `frames_per_turn = 1`; `loop.py:1708`, `:1825`, `:1883`; `config.py:208` |
| 8 | The safety check on the click | One hosted decider call per line that changes something, started when the line is parsed. Bound 2.5 s. A click on a pixel always waits for it. | `loop.py:1875`; `config.py:215` `risk_timeout_s = 2.5`; `src/freefall/safety/gate.py:1625`, `:1882`; fast path rules at `gate.py:26`-`:40` |
| 9 | Send the line to the app and post the click | 50 ms between button down and up. | `app/Sources/FreefallCore/EventPlan.swift:109` |
| — | **First action happens here** | | |
| 10 | Wait for the screen to react | Up to 1.5 s. | `config.py:210` `app_response_timeout_s = 1.5`; `loop.py:2124`-`:2137` |
| 11 | Check that the task is done | One more decider call, "step_done". | `loop.py:2256`-`:2279`, `:2485`; `loop.py:171` `verify_done = True` |
| — | **Done is reported here** | | |

Freefall publishes its own timing of this path. With speech to text at 300 ms, the planner's first
token at 1200 ms and the safety decision at 400 ms, all simulated, the click scenario gives a
median of **2460 ms from end of speech to the first action** and **2988 ms to done**
(`BENCHMARKS.md:60`, `:68`). The end-of-speech step alone measures 520 to 540 ms
(`BENCHMARKS.md:269`-`:275`). The steps add up: 520 + 300 + 1200 + 400 is 2420 ms.

Three more waits apply in other cases:

- **After the user touches the mouse or keyboard,** the run waits until the user has been idle
  for 1.5 s (`loop.py:2339`-`:2341`).
- **A command older than 1.5 s is refused as stale** (`ClientSession.swift:33` `staleMs = 1500`,
  `:1247`).
- **With no change on screen, a frame is still sent every 2 s** (`config.py:197`
  `heartbeat_s = 2.0`).

### 4.3 Where the brief's list no longer matches the source

The brief listed six causes. Four hold at this commit. Two have changed.

- **Still true:** the Python child over a local WebSocket; capture capped at 4 fps with CPU JPEG;
  a hosted risk score before a pixel click, up to 2.5 s; up to 1.5 s of settle wait and another
  model call to confirm done; one screenshot per turn.
- **Changed: the click no longer waits for the cursor animation.** The animation still lasts
  0.55 to 1.2 s (`app/Sources/FreefallClient/UI/Theme.swift:98`,
  `min(max(d / 900, 0.55), 1.2)`). But the code now says "It flies alongside the action: the
  action never waits for it to land." (`ClientSession.swift:34`-`:35`) and starts the flight and
  the action together (`ClientSession.swift:1271`-`:1284`). Whether an earlier release waited was
  not checked.
- **Softened: not every action waits for the risk model.** A first tier lets pressing or typing
  into an ordinary named text field through without a decider call (`gate.py:26`-`:40`). And when
  a turn acted but did not say done, the done check now runs beside the next planner call
  (`loop.py:2350`-`:2361`, `early_done_threshold = 0.8` at `loop.py:176`).

### 4.4 Why it is slow, in one paragraph

The model's time to first token, about 1.2 s in Freefall's own figures, is the largest single
piece and Freefall cannot change it. Everything else is added by its design: half a second to be
sure speech ended, a separate transcription request, a second model asked about each click, and a
third call to agree the task is finished. The model sees one still picture per turn, at most a
quarter of a second old, and nothing while an action runs. So every step is a full round trip,
where Skydive streams.

### 4.5 Worth copying

- **Run each line as it streams.** `loop.py:1883`-`:1934`. This is also what Skydive does (1.2).
- **Start the safety check the moment a line is parsed,** not when it reaches the front of the
  queue. `loop.py:1875`.
- **Answer simple requests with no model at all.** "Scroll down" and the like are matched locally
  (`src/freefall/instant.py`); the scroll scenario's first action is at 875 ms, almost all of it
  end-of-speech and transcription (`BENCHMARKS.md:66`).
- **Give the model named elements as well as pixels.** The app sends a table of on-screen
  controls read through Accessibility; the model can write `press #N` (`loop.py:1714`,
  `ClientSession.swift:1291`).
- **Refuse a command whose picture is stale.** `ClientSession.swift:1247`.
- **Hard rules before any model.** Dangerous shell text is denied and delete, quit and send
  shortcuts always ask, without a model call (`gate.py:3`-`:9`).
- **Start transcribing during the pause,** before the end of speech is certain. `early.py:87`.
- **Name the clocks and publish them.** `BENCHMARKS.md:39`-`:48` defines endpoint, feedback,
  pointer, action, answer and done, all from the end of speech.
- **Keep the Stop path off the input queue.** "Never block the serial input queue (and therefore
  Stop) on a wait." `ClientSession.swift:1251`.

### 4.6 To do differently

- **One process.** No WebSocket and no JPEG copy between capture and planner.
- **Encode on the GPU, or not at all.** Skydive uses a hardware H.264 path (1.11).
- **More than four frames a second, and frames during actions.**
- **No hosted model between the plan and the click.** Use local rules, and let the planner itself
  mark a risky action and its pause, as Skydive's `confirm` does (1.4).
- **No separate "is it done" call on the path the user waits on.** Let the next frame answer.
- **Shorter end-of-speech wait.** Freefall measured that below 500 ms its detector cut words off
  (`vad.py:11`). An engine that takes audio directly does not need the step at all.

### 4.7 Licence

Freefall is under the MIT licence, "Copyright (c) 2026 Freefall contributors" (`LICENSE`;
`pyproject.toml:10`). MIT allows copying, changing and shipping the code, in open or closed
products, provided the copyright notice and the licence text stay with any substantial part that
is copied. FlyHigh is also MIT, so the two are compatible.

**FlyHigh still writes its own code.** Freefall's design is the thing to avoid, its brain is
Python, and Tilak decided on one native Swift process. Ideas and measured facts are taken from
it; source is not. If a piece is ever copied, its notice goes with it.

---

## 5. What this means for FlyHigh

Tilak's decisions of 17 December 2026 stand as given in the brief: MIT, the user's own key, no
server of ours, macOS 26 on Apple silicon, one native Swift app whose loop runs in one process,
the model behind one module, and both a turn-based engine and an always-listening engine with
the bench choosing the default. Nothing below changes them. On the same day he decided that a
small login helper keeps the keyboard shortcut alive after FlyHigh is quit, as Skydive's does
(1.1); it is the only other program FlyHigh has.

One exception to "one process" was decided the same day, after this study: a user with a Claude
plan may run Claude through the Claude Code program they installed, because Anthropic allows a
plan in another app in no other way. That route puts a second program between seeing and
acting and is offered as the slower one (AGENTS.md, "Claude on a Claude plan, through the
user's Claude Code").

### 5.1 Capture

- **Recommendation: capture with ScreenCaptureKit and leave FlyHigh's own windows out.** Skydive
  does both (1.11, 1.5).
- **Recommendation: keep frames on the GPU.** Freefall's CPU JPEG at 4 fps is its capture cost
  (4.2, steps 3 and 4).
- **Recommendation: stamp every frame with its capture time and carry that stamp to the command
  it led to.** Skydive measures `capture_to_ready_ms` this way (1.12), and both Skydive and
  Freefall drop commands tied to a stale picture (1.2, 4.5).
- **Recommendation: send a frame after each action without being asked.** No public API takes a
  video stream (3.1), so "continuous" for FlyHigh means frames pushed into the next request as
  soon as the screen changes.
- **Recommendation: with several displays, send one main view plus small thumbnails.** Skydive
  does (1.11).
- **Fact to design around:** screenshot coordinates are the model's coordinates. Every vendor
  says so (3.2, 3.5), and Skydive's commands use picture pixels (1.2).

### 5.2 Hearing

- **Fact:** Terra takes no audio (3.2). The turn-based engine needs speech turned into text
  first, or a voice model in front of it.
- **Fact:** Freefall spends 500 ms deciding that speech ended and one more request transcribing
  it (4.2).
- **Recommendation: for the turn-based engine, transcribe while the user speaks and send the
  request on a short pause,** then cancel and resend if the user carries on. Skydive appends
  typed text as it is typed (1.11) and starts before the request is complete (2.2).
- **Fact:** Gemini Live Duplex hears continuously but accepts no typed text during a session
  (3.4). Typed requests need another route in that engine.
- **Recommendation: muting must be one click and must be visible.** OpenAI bills listening time
  and says so twice (2.5); Google warns about bystanders (3.4).

### 5.3 The model module

- **Recommendation: the module's contract is "frames, audio or text in; command lines out, as a
  stream".** That fits Terra over streamed Responses, and it fits Skydive's design (1.2).
- **Recommendation: the turn-based engine asks Terra for plain text lines, not the built-in
  `computer` tool.** The tool returns a whole `computer_call` and expects one screenshot back per
  call (3.2), which is the loop the announcement calls the old way (2.2). Plain streamed text
  lets the hands start on the first line.
- **Recommendation: tell the model the time.** Skydive sends a monotonic clock, the frame time
  and the round-trip time, and offers `wait TIMESTAMP` (1.3).
- **Recommendation: tell the model what ran.** Skydive sends "Confirmed commands" and command
  feedback with the next picture (1.2, 1.3).
- **Fact:** the always-listening engine cannot be a like-for-like copy of Skydive. No public
  service takes continuous video and writes text while it listens. It is built on OpenAI's
  Realtime models, which hear, take still pictures and answer in streamed text, and on Gemini
  Live 1, which can only speak and gives its commands as a function call. Gemini Live Duplex
  and GPT-Live cannot drive the grammar (`live-services.md`).
- **Recommendation: the bench records Skydive's clocks by the same names,** so numbers can be
  compared: capture to ready, ready to start, execution, and speech or submit to first action
  (1.12).
- **Fact:** Fast mode doubles Terra's price and promises no latency figure (3.2). The bench has to
  measure whether it is worth it.

### 5.4 Hands

- **Recommendation: adopt Skydive's line grammar as the starting point:** one command per line;
  `move`, `click`, `hold`, `release`, `press`, `hotkey`, `text`, `scroll`, `sleep`, `wait`,
  `confirm` (1.3). It is proven in a shipping product, and a reply in this form can be executed
  line by line while it streams. Whether the public Terra model writes it as reliably as
  Skydive's own does is for the bench to show.
- **Recommendation: on a failed line, skip the rest of the reply and release everything held.**
  Skydive and Anthropic both do (1.2, 3.5).
- **Recommendation: three quiet periods, for pointer, keyboard and click, each a setting.**
  Skydive has exactly these (1.7).
- **Recommendation: three cursor speeds, deliberate, balanced and fast, with fast moving at
  once.** Skydive has these (1.7), and all three OpenAI pages treat the speed as a main setting
  (2.6).
- **Recommendation: never make the action wait for an animation.** Freefall removed that wait
  (4.3).
- **Recommendation: post input with CGEvent first, and treat the IOHID path as a later option.**
  Skydive offers both and warns that the IOHID path can fail on position (1.6). The build thread
  must read Apple's current documentation for both before choosing; this study did not.
- **Recommendation: subtract the model's own reply time from a requested sleep.** Skydive appears
  to (1.3).
- **Recommendation: named system shortcuts read from the user's settings,** not hard-coded keys.
  Skydive does (1.3).

### 5.5 Safety

- **Fact:** FlyHigh has no server, so it cannot run OpenAI's two-tier check (2.3).
- **Recommendation: no hosted model call between a planned action and its execution.** This is
  Freefall's most avoidable cost (4.2, step 8).
- **Recommendation: local hard rules first,** as Freefall has them (4.5): deny dangerous shell
  text, always pause before delete, quit, send and pay.
- **Recommendation: let the planner mark a risky action with a `confirm` line that sets the
  pause,** and let the user skip it with a key or cancel it. This is Skydive's design (1.4, 2.3).
- **Recommendation: the user's input always wins, and FlyHigh says honestly what "wins" means.**
  OpenAI's own pages disagree on this point (2.6).
- **Recommendation: Stop is Esc twice within a second, a shortcut, and a button, and it releases
  all held input.** (1.9, 2.6)
- **Recommendation: treat password managers, system authorisation dialogs and terminals as
  special targets from the first version.** Skydive lists them (1.6).
- **Recommendation: store nothing by default.** Skydive's promise is no pictures, video or audio
  kept (2.4). FlyHigh sends frames to whichever vendor the user chose, under that vendor's terms,
  and should say so in setup.

### 5.6 Overlay

- **Recommendation: drawing commands with ids,** so a mark can be changed or removed: line,
  circle, arc, polyline, box, label and a glass panel (1.5).
- **Recommendation: the overlay is not captured,** so the model never mistakes its own marks for
  the app, and the model is told so (1.5).
- **Recommendation: the user can remove any mark by hand.** (1.5; Help Center, "Clear a pointer,
  drawing, or note")
- **Recommendation: answers can be shown as text on screen, not only spoken.** The announcement
  gives the reason: faster than turn-by-turn voice (2.2).
- **Recommendation: overlay windows let clicks through.** (1.6)

### 5.7 Setup

- **Recommendation: Screen Recording and Accessibility are required, microphone is optional,**
  with a guide that opens the right pane of System Settings (1.8).
- **Recommendation: handle the restart that Screen Recording needs inside the app.** (1.8)
- **Recommendation: check the chosen shortcut against Spotlight, the input-source switch and
  other launchers.** Skydive's default is Control + Space (Help Center, "Use Skydive"), and its
  binary has code for exactly these clashes (1.8).

### 5.8 Open questions for Tilak

These are not decided anywhere. Each is his.

1. **The shortcut after quitting.** Skydive keeps its shortcut alive with a small login helper
   (1.1). Decided by Tilak on 17 December 2026: FlyHigh has such a helper too (FLY-16; AGENTS.md,
   "The shortcut and its helper").
2. **Typing in the always-listening engine.** Settled by how it was built (FLY-20): it runs on
   OpenAI's Realtime models and on Gemini Live 1, and both take typed text in a session.
3. **Whether the always-listening engine stays in scope as specified.** Settled: Tilak decided on
   17 December 2026 that both engines get built. It is not built on Gemini Live Duplex, for the
   limits named in 3.4; the reasons and the services used are in `live-services.md`.
4. **Memory.** Skydive keeps tasks, notes and a permanent memory on the Mac (1.10). Does FlyHigh
   get any of the three in its first version?
5. **Local recordings.** Skydive can save a movie and a log of each task (1.7). Does FlyHigh
   offer this, off by default?
6. **Which apps are off limits by default,** and whether the user can lift the limit (1.6, 5.5).
7. **The length of the default pause before a risky action,** and which actions count as risky
   (1.4, 2.3).
8. **The default cursor speed and the three quiet periods.** Skydive's numbers are not in its
   binary (1.7); FlyHigh needs its own.

---

## 6. What was not checked

- Skydive was never run. Nothing in part 1 is observed behaviour.
- Default values of Skydive's settings, and its cursor speeds in points per second, are filled in
  at run time and are not in the strings.
- The model's system prompt is not in the binary. A field `system_prompt_template_sha256` is.
  **Inference:** the prompt is a template held by the server.
- The `click`, `press`, `hold`, `stop`, `hangup` and `canvas` argument forms are only partly
  visible (1.3, 1.5).
- Apple's documentation for ScreenCaptureKit, VideoToolbox, CGEvent and IOHID was not read for
  this study. The build threads must read it for the APIs they use.
- OpenAI's pricing page was searched for a computer-tool fee and none was found; the Realtime
  image frame rate, and the prices of `gemini-4-live`, were not read (3.2, 3.3, 3.4).
- Freefall releases before commit `8fc22dd` were not read (4.3).
- The Skydive livestream linked from the announcement was not watched.
