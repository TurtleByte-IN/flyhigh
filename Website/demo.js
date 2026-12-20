(() => {
  "use strict";
  const one = (selector) => document.querySelector(selector),
    all = (selector) => Array.from(document.querySelectorAll(selector));
  const nav = one(".main-nav"),
    menu = one(".nav-toggle");
  function showMenu(open) {
    nav.classList.toggle("open", open);
    menu.setAttribute("aria-expanded", String(open));
    menu.querySelector("span").textContent = open ? "Close" : "Menu";
    menu.querySelector("use").setAttribute("href", open ? "#close" : "#hamburger");
  }
  menu.addEventListener("click", () => showMenu(!nav.classList.contains("open")));
  nav.addEventListener("click", (e) => {
    if (e.target.closest("a")) showMenu(false);
  });
  document.addEventListener("click", (e) => {
    if (!nav.contains(e.target) && nav.classList.contains("open")) showMenu(false);
  });
  nav.addEventListener("focusout", (e) => {
    if (e.relatedTarget && !nav.contains(e.relatedTarget)) showMenu(false);
  });
  const compactNav = matchMedia("(max-width:880px)");
  function onChange(query, fn) {
    if (query.addEventListener) query.addEventListener("change", fn);
    else query.addListener(fn);
  }
  onChange(compactNav, () => {
    const focused = document.activeElement;
    showMenu(false);
    if (compactNav.matches && one("#links").contains(focused)) menu.focus({ preventScroll: true });
    else if (!compactNav.matches && focused === menu) one("#links a").focus({ preventScroll: true });
  });
  nav.classList.add("enhanced");

  const tasks = {
    folder: {
      words: "Make a folder on the desktop called Receipts.",
      app: "Finder",
      working: "Creating a folder…",
      next: "Naming the folder…",
      result: "Receipts is on the desktop.",
    },
    mail: {
      words: "Reply to the last email saying I’ll be there.",
      app: "Mail",
      working: "Opening the last email…",
      next: "Writing a reply…",
      result: "Reply ready for review.",
    },
  };
  const reduced = matchMedia("(prefers-reduced-motion: reduce)"),
    narrow = matchMedia("(max-width:767px)");
  const sample = one(".sample"),
    scene = one(".scene"),
    status = one("#status-text"),
    statusLine = one("#status-line");
  const primary = one("#play-sample"),
    cancel = one("#cancel-sample"),
    decision = one("#decision");
  const decline = one("#decline-sample"),
    send = one("#send-sample"),
    hint = one("#escape-hint");
  const taskButtons = all("[data-task]"),
    modeButtons = all("[data-mode]");
  const said = one("#said"),
    pending = one("#pending");
  // The existing demo timeline gives the request its first 2.4 seconds. For a
  // spoken request, map that interval onto the recording, not the wall clock.
  const requestMs = 2400;
  let voice = null;
  let stalledMs = 0;
  const state = {
    task: "folder",
    mode: "typed",
    phase: "ready",
    paused: false,
    elapsed: 0,
    last: 0,
    frame: 0,
  };
  const inProgress = () => ["type", "voice", "work", "edit"].includes(state.phase);
  const canCancel = () => inProgress() || state.phase === "confirm";
  const describe = (node, text) => {
    if (node.textContent !== text) node.textContent = text;
  };
  const highlight = (buttons, key) =>
    buttons.forEach((b) => b.setAttribute("aria-pressed", String(b.dataset[key] === state[key])));
  const focusHere = (node) => node.focus({ preventScroll: true });
  function reveal(node) {
    const box = node.getBoundingClientRect();
    if (box.top < 12 || box.bottom > window.innerHeight - 12)
      node.scrollIntoView({ block: "nearest", behavior: reduced.matches ? "instant" : "smooth" });
  }
  function writeRequest() {
    const words = tasks[state.task].words;
    let n = words.length;
    if (!reduced.matches && (state.phase === "type" || state.phase === "voice")) {
      n = Math.floor(Math.min(1, state.elapsed / 2100) * words.length);
      if (state.phase === "voice" && n < words.length) n = words.lastIndexOf(" ", n) + 1;
    }
    describe(said, words.slice(0, n));
    describe(pending, words.slice(n));
  }
  function draw() {
    const t = tasks[state.task],
      mail = state.task === "mail",
      phase = state.phase;
    const active = inProgress(),
      awaiting = phase === "confirm",
      editing = phase === "edit";
    const showOutput = editing || ["ready", "result", "confirm", "sent"].includes(phase);
    highlight(taskButtons, "task");
    highlight(modeButtons, "mode");
    sample.dataset.phase = phase;
    scene.dataset.active = String(active);
    scene.dataset.paused = String(state.paused);
    describe(one("#full-request"), t.words);
    describe(one("#application"), t.app);
    writeRequest();
    const messages = {
      ready: t.result,
      type: "Typing the sample…",
      voice: "Listening to a sample…",
      work: t.working,
      edit: t.next,
      confirm: "Send this message?",
      sent: "Sent in this sample.",
      cancelled: "Sample cancelled.",
      result: t.result,
    };
    describe(status, state.paused ? "Paused." : messages[phase]);
    one("#folder-result").hidden = mail || !showOutput;
    one("#mail-result").hidden = !mail || !showOutput;
    one(".rest-pointer").toggleAttribute("hidden", showOutput || phase === "cancelled");
    describe(one("#folder-name"), editing ? "untitled folder" : "Receipts");
    describe(one("#mail-title"), phase === "sent" ? "Sent reply · Sample" : "Reply to last email");
    describe(one("#mail-text"), editing ? "I’ll be…" : "I’ll be there.");
    const label = active
      ? state.paused
        ? "Resume"
        : "Pause"
      : phase === "ready"
        ? "Play sample"
        : "Replay";
    primary.querySelector("use").setAttribute("href", active && !state.paused ? "#pause" : "#play");
    describe(primary.querySelector("span"), label);
    cancel.hidden = !active;
    decision.hidden = !awaiting;
  }
  let escapeTimer = 0;
  function clearEscape() {
    clearTimeout(escapeTimer);
    escapeTimer = 0;
    describe(hint, "");
  }
  function halt() {
    cancelAnimationFrame(state.frame);
    state.frame = 0;
    state.last = 0;
  }
  function stopVoice() {
    voice?.pause();
    voice = null;
    stalledMs = 0;
  }
  function reset(phase) {
    halt();
    stopVoice();
    clearEscape();
    state.paused = false;
    state.elapsed = 0;
    state.phase = phase;
    draw();
  }
  function finish() {
    const focused = document.activeElement,
      wasHere = sample.contains(focused);
    const ask = state.task === "mail";
    reset(ask ? "confirm" : "result");
    // Never turn a focused Pause button into a Send action. Tab goes to Cancel first.
    if (ask && wasHere) {
      focusHere(statusLine);
      reveal(decision);
    } else if (focused === cancel) {
      focusHere(primary);
    }
  }
  function advance(delta) {
    if (!voice) {
      state.elapsed += delta;
      return;
    }
    if (voice.ended) {
      stopVoice();
      state.elapsed = requestMs;
      return;
    }
    const position = voice.duration ? voice.currentTime / voice.duration : 0;
    const elapsed = Math.min(requestMs, position * requestMs);
    stalledMs = elapsed > state.elapsed ? 0 : stalledMs + delta;
    // A broken download must not freeze the example or start speaking late.
    if (voice.error || stalledMs >= requestMs) stopVoice();
    else state.elapsed = elapsed;
  }
  function tick(now) {
    if (!inProgress() || state.paused || document.hidden) return;
    advance(Math.max(0, now - state.last));
    state.last = now;
    const ms = state.elapsed;
    if (ms >= 5400) {
      finish();
      return;
    }
    const phase = voice || ms < requestMs ? state.phase : ms < 3850 ? "work" : "edit";
    if (phase !== state.phase) {
      state.phase = phase;
      draw();
    } else if (ms < requestMs && !reduced.matches) writeRequest();
    state.frame = requestAnimationFrame(tick);
  }
  function runClock() {
    halt();
    if (!inProgress() || state.paused || document.hidden) {
      voice?.pause();
      return;
    }
    if (voice) {
      // Start in the click handler. Ignore a rejection from a replaced or
      // paused clip; if playback is blocked, the text-only timeline still runs.
      const clip = voice;
      clip.play().catch((error) => {
        if (voice === clip && error.name !== "AbortError") stopVoice();
      });
    }
    state.last = performance.now();
    state.frame = requestAnimationFrame(tick);
  }
  function play() {
    reset(state.mode === "spoken" ? "voice" : "type");
    if (state.phase === "voice") voice = new Audio(`${state.task}.mp3`);
    runClock();
  }
  function endSample(phase) {
    if (!canCancel()) return;
    const restore = sample.contains(document.activeElement) || document.activeElement === document.body;
    reset(phase);
    if (restore) {
      focusHere(primary);
      reveal(primary);
    }
  }
  taskButtons.forEach((b) =>
    b.addEventListener("click", () => {
      state.task = b.dataset.task;
      state.mode = state.task === "mail" ? "spoken" : "typed";
      reset("ready");
    }),
  );
  modeButtons.forEach((b) =>
    b.addEventListener("click", () => {
      state.mode = b.dataset.mode;
      play();
      if (narrow.matches) reveal(one(".sample-actions"));
    }),
  );
  primary.addEventListener("click", () => {
    if (!inProgress()) {
      play();
      return;
    }
    clearEscape();
    state.paused = !state.paused;
    runClock();
    draw();
  });
  cancel.addEventListener("click", () => endSample("cancelled"));
  decline.addEventListener("click", () => endSample("cancelled"));
  send.addEventListener("click", () => {
    if (state.task === "mail" && state.phase === "confirm") endSample("sent");
  });
  all("[data-preview]").forEach((b) =>
    b.addEventListener("click", () => {
      state.task = "folder";
      state.mode = b.dataset.preview;
      play();
      focusHere(primary);
      const target = narrow.matches ? sample : one("#examples");
      target.scrollIntoView({
        block: narrow.matches ? "center" : "start",
        behavior: reduced.matches ? "instant" : "smooth",
      });
    }),
  );
  document.addEventListener("keydown", (event) => {
    if (event.defaultPrevented || event.isComposing) return;
    if (event.repeat && (event.key === "Enter" || event.key === " ") && sample.contains(event.target)) {
      event.preventDefault();
      return;
    }
    if (event.key !== "Escape" || event.repeat) return;
    if (nav.classList.contains("open")) {
      showMenu(false);
      menu.focus();
      return;
    }
    if (!canCancel()) return;
    event.preventDefault();
    if (escapeTimer) {
      endSample("cancelled");
      return;
    }
    describe(hint, "Press Escape again to cancel.");
    escapeTimer = setTimeout(clearEscape, 1000);
  });
  // Motion preferences change presentation, never the time available to intervene.
  onChange(reduced, writeRequest);
  document.addEventListener("visibilitychange", runClock);
  draw();
  document.documentElement.classList.add("interactive");
})();
