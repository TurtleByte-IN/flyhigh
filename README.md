# FlyHigh

Talk to your Mac, or type, and FlyHigh works your apps for you. Ask it to "reply to the last
email saying I'll be there" or "make a folder on the desktop called Receipts", and it does the
task in your apps with its own pointer, while you watch, pause or take over at any moment.

FlyHigh is free and open source (MIT). It uses the AI model you choose: your own key, the
ChatGPT plan you already pay for, or the Claude Code you already have. There is no account with
us, no server of ours and nothing to pay us.

**FlyHigh is early (version 0.1).** Expect rough edges, and watch what it does.

[Try the folder and email examples on the FlyHigh website](https://flyhigh.turtlebyte.in/#examples).
The samples run in the page. They don’t access your microphone, files or email.

## Download

You need a Mac with Apple silicon (M1 or later) on macOS 26 or later.

1. Download [**FlyHigh.dmg**](https://github.com/TurtleByte-IN/flyhigh/releases/latest/download/FlyHigh.dmg)
   from the [latest release](https://github.com/TurtleByte-IN/flyhigh/releases/latest).
2. Open it and drag FlyHigh into Applications.
3. Open FlyHigh from Applications. macOS asks once whether to open an app downloaded from the
   internet: choose **Open**. FlyHigh is signed and notarised by Apple.

FlyHigh lives in the menu bar as a feather; it has no Dock icon. Setup opens the first time and
walks you through permissions, your model, your shortcut and two practice tasks.

## Permissions it asks for

- **Screen Recording**, to see the app it works in. Setup offers to restart FlyHigh once after you allow it.
  macOS also asks, the first time and about once a month, whether FlyHigh may keep recording
  the screen: setup brings that question up for you, so it never lands in the middle of a task.
- **Accessibility**, to read an app's buttons, fields and menus and to click and type.
- **Microphone**, only if you want to speak your tasks. You can skip it.

Setup opens each pane of System Settings and shows a card with FlyHigh's icon: drag it into the
list, or use the **+** button, then switch FlyHigh on. FlyHigh never answers a permission
question for itself or for another app; those are always yours.

## Connect a model

Choose a model in setup, or later under **Settings → Models**.

- **OpenAI**: **Sign in with ChatGPT** to use your ChatGPT Plus or Pro plan, or add an API key.
  On a plan, **Manage usage** opens ChatGPT's limits; FlyHigh never switches to a key when the
  plan runs out.
- **Claude**: add an Anthropic API key, or use the Claude plan you already have through
  **Claude Code** installed on this Mac. Sign in to Claude Code yourself with
  `claude auth login` in Terminal; FlyHigh never sees your Claude sign-in. This route is
  slower, because FlyHigh runs Claude Code for each task.
- **Gemini**: add a Google API key.
- **A local model**: any server that speaks OpenAI's Chat Completions, such as one on this Mac;
  no key needed.

Keys and sign-ins are kept in your login Keychain. A key is checked by asking its provider
directly, and what you use is billed by that provider to you.

## Using it

- **Type**: press **Control+Space** (you can change it) and type a task. Return starts it in the
  app in front. Shift+Return adds a line.
- **Speak**: press the microphone in the bar, or **Start listening** in the feather menu, and
  say the task. It starts as soon as you stop speaking. Keep talking: each new command waits
  its turn, a command that starts with "No, …" changes the one that runs, and "yes" or "no"
  answers a question FlyHigh asks. Listening ends 15 seconds after your last command. Speech
  is turned into text on your Mac.
- **Watch**: the bar shows what FlyHigh does. Its pointer and on-screen notes can be switched
  off in the feather menu (**Show pointer**, **On-screen notes**).

### Staying in charge

- **Stop**: press Escape twice, press **Cancel** in the bar, or say "stop".
- **Take over**: move the pointer or type yourself and FlyHigh pauses at once; **Resume** in
  the bar or the feather menu carries on.
- **Risky steps wait**: before a payment, a permanent deletion, a password, closing unsaved
  work and the like, the bar counts down (3 seconds unless you change it) so you can cancel;
  **Now** goes ahead at once.
- **Nothing is sent without you**: a message FlyHigh writes stays as a draft until you press
  **Send** or say "yes". There is no countdown.
- **Off limits**: FlyHigh never answers macOS's permission questions and never works in
  Privacy & Security in System Settings. Under **Settings → Safety** you can block apps, or
  allow ones FlyHigh leaves alone.

## Always-listening models

After the usual models, the list offers two that hear you and see the screen as you speak, each
with an API key only:

- **GPT-Realtime-2.1** (OpenAI) acts well on the buttons, fields and menus an app lists, and
  often misses what it can only see in the picture.
- **Gemini Live 1** (Google) is **Experimental**: it starts acting soonest after you speak, but
  some of its commands come out malformed and fail, many of its on-screen notes are not drawn,
  some lines it draws come out too thick or thin, and in tests it heard "stop" as another word.

With these, the sound of your request goes to OpenAI or Google instead of being turned into
text on your Mac.

## Privacy

- FlyHigh has no server. What it sends goes straight from your Mac to the model provider you
  chose (OpenAI, Anthropic, Google, or your local server), under that provider's terms:
  your request, pictures of the screen, and the list of buttons and fields of the app it works
  in. **Settings → Data sharing** says who receives what.
- By default FlyHigh sees only the app it is working in, never the rest of the screen. Under
  **Settings → Privacy** you can share one chosen app or the whole screen instead.
- Password fields are blacked out before a picture leaves your Mac.
- Keys and sign-in tokens stay in your login Keychain.

## The shortcut after quitting

Under **Settings → Shortcut** you can switch on a small helper that keeps Control+Space working
after you quit FlyHigh: pressing it opens FlyHigh again. It needs no permission and does nothing
else. macOS lists it under **System Settings → General → Login Items & Extensions**, where you
can switch it off too. The same page in Settings can start FlyHigh when you log in.

## Remove FlyHigh

Choose **Quit FlyHigh** in the feather menu and move FlyHigh from Applications to the Trash. The
helper leaves by itself when the app is gone. Keys stay in your login Keychain until you remove
them in Keychain Access (entries whose name starts with `in.turtlebyte.flyhigh`).

## Licence

[MIT](LICENSE).
