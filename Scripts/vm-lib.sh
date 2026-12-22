# shellcheck shell=bash disable=SC2034
# Shared by Scripts/vm-setup, Scripts/vm-test and the checks in Scripts/vm-checks. Sourced, not run.
#
# What the virtual Mac is: a macOS 26.6.2 guest run by Tart on Apple's Virtualization framework,
# with one 1024 by 768 point display at 2x and System Integrity Protection off. `tart exec` starts
# commands in the guest's logged-in session without a network. Scripts/vm-guest-setup writes
# FlyHigh's permissions into the guest's permission database for a certificate made in the guest,
# and every build is signed with it there, so the grants hold for every build. It takes about 17 GB
# in ~/.tart.
#
# What the virtual Mac cannot do:
# - Speed numbers: the guest has no hardware JPEG encoder, and its timing is slower and uneven.
# - The microphone: the guest is started with --no-audio; with audio on, Tart joins it to this
#   Mac's own microphone and speakers. Recorded audio is played to Hearing instead.
# - Speech to text: the guest has no speech model and cannot fetch one.
# - A global shortcut fired by posted keys, as on a user's Mac: System Integrity Protection is off
#   in the guest. `guest_keys` presses the virtual keyboard from outside.
# - More than one display: Tart gives a guest exactly one.
# - FlyHigh's own consent windows: the grants are written directly.
# - Prompts for files and folders, system audio, a system extension, Touch ID: macOS asked nothing,
#   or the guest has no sound device, entitlement or sensor.
# - macOS's protections: with System Integrity Protection off, what the guest allows may be refused
#   on a user's Mac.
# - The monthly question whether an app may keep recording the screen: Scripts/vm-test dates its
#   next reminder 2099 (`screen_recording_record`).
# So the checks do not show: speed; macOS 27, where System Settings is laid out differently; a
# Developer ID build firing another app's shortcut with System Integrity Protection on; Allow
# clicked in the consent windows; a person's voice, echo cancellation, a second display, a
# trackpad; whether the icon, the glyph and the command bar look right.

# The image the virtual Mac is made from: Cirrus Labs' macOS 26 image with Homebrew and the Tart
# guest agent, pinned to the build this was set up and tested with (uploaded 5 December 2026).
VM_IMAGE="ghcr.io/cirruslabs/macos-tahoe-base@sha256:f747a1980f560701c3f91ea5559371df4d12d2ff78a4b0bf34ba2d48135bb51a"

# Raise this when Scripts/vm-setup or Scripts/vm-guest-setup changes what the clean state holds:
# `make vm-test` then refuses the old clean state and asks for `make vm-setup`.
VM_SETUP_VERSION=1
VM_CLEAN="flyhigh-clean-$VM_SETUP_VERSION"

# Inside the guest. The image's user is admin, password admin, logged in at boot.
GUEST_HOME="/Users/admin"
GUEST_BUILD="$GUEST_HOME/flyhigh"
GUEST_APP="$GUEST_BUILD/FlyHigh.app"
GUEST_SHARED="/Volumes/My Shared Files"
# The certificate FlyHigh.app is signed with inside the guest, and the keychain that holds it.
# Neither is a secret: the key is made inside the guest, never leaves it and is trusted nowhere.
GUEST_SIGNER="FlyHigh Virtual Mac"
GUEST_KEYCHAIN="$GUEST_HOME/Library/Keychains/flyhigh-signing.keychain-db"
GUEST_KEYCHAIN_PASSWORD="flyhigh"

# Locks that keep at most two virtual Macs running: macOS runs no more than two macOS guests.
VM_STATE_DIR="$HOME/Library/Caches/in.turtlebyte.flyhigh/vm"

die() {
	echo "$(basename "$0"): $*" >&2
	exit 1
}

need_tart() {
	command -v tart >/dev/null || die "Tart is missing. Install it: brew install openai/tools/tart"
}

# Whether the local virtual Mac $1 exists. Asks Tart about that one virtual Mac and prints
# nothing; when the answer is no, VM_EXISTS_ANSWER holds what Tart said.
# Not `tart list --quiet | grep -qx`: that once said no for a virtual Mac that existed, while two
# other runs were using theirs (FLY-41). It did not happen again in about 6,800 tries, also while
# other runs made, ran and deleted their copies, so why is not known. `tart get` reads only that
# virtual Mac's own folder: no list of the others, no pipe, and Tart's own reason when it says no.
vm_exists() {
	VM_EXISTS_ANSWER="$(tart get "$1" 2>&1 >/dev/null)"
}

# Starts the virtual Mac $1 with no window, no sound, no shared clipboard and no Dock icon, and
# leaves it running in the background. The rest of the arguments go to `tart run`.
# Sets VM_PID and VM_LOG. The log holds the password of the guest's local VNC server: keep it
# out of the results.
vm_start() {
	local name="$1"
	shift
	VM_LOG="$(mktemp -t flyhigh-vm-log)"
	tart run --no-graphics --no-audio --no-clipboard --vnc-experimental "$@" "$name" >"$VM_LOG" 2>&1 &
	VM_PID=$!
}

# Waits until the guest's user is logged in, answers commands and shows a desktop.
# $1: the virtual Mac's name.
vm_wait() {
	local name="$1" tries=0
	until tart exec "$name" /usr/bin/pgrep -qx Dock 2>/dev/null; do
		kill -0 "$VM_PID" 2>/dev/null || { grep -v '^VNC server' "$VM_LOG" >&2; die "the virtual Mac stopped while starting"; }
		tries=$((tries + 1))
		[ "$tries" -lt 180 ] || die "the virtual Mac did not log in within three minutes"
		sleep 1
	done
	# macOS's own setup screens cover the whole display and swallow every click.
	! tart exec "$name" /usr/bin/pgrep -qf 'Setup Assistant' \
		|| die "the virtual Mac shows macOS's setup screens instead of a desktop. Make the clean state again: make vm-setup ARGS=--force"
	# The image comes back with the Terminal window its makers left open.
	tart exec "$name" /usr/bin/pkill -x Terminal || true
}

# The address of the guest's VNC server, as flyhigh-vm-keys takes it.
vm_vnc_url() {
	sed -n 's/^VNC server is running at \(vnc:.*\)$/\1/p' "$VM_LOG" | head -n 1
}

# Stops the virtual Mac started by vm_start. $1: its name.
vm_stop() {
	tart stop "$1" --timeout "${2:-5}" >/dev/null 2>&1 || true
	[ -z "${VM_PID:-}" ] || wait "$VM_PID" 2>/dev/null || true
	rm -f "${VM_LOG:-}"
}

# --- For the checks. Scripts/vm-test sets VM, VM_VNC_URL, VM_KEYS, RESULTS and GUEST_RESULTS. ---

# Runs a command inside the guest, in its logged-in user's session.
guest() {
	tart exec "$VM" "$@"
}

# Runs a shell script inside the guest. The script is the one argument.
guest_sh() {
	tart exec "$VM" /bin/bash -c "$1"
}

# Presses chords on the guest's own keyboard, as a person at a real keyboard would: ctrl+space.
# click@X,Y clicks the guest's own pointer, X and Y fractions of its display from the top left.
guest_keys() {
	"$VM_KEYS" "$VM_VNC_URL" "$@"
}

# Saves a picture of the guest's screen into this check's results. $1: a name without extension.
guest_screenshot() {
	guest /usr/sbin/screencapture -x "$GUEST_RESULTS/$1.png"
}

# Works an app in the guest the way FlyHigh's loop will: maps it with Hands, asks Safety about
# each command line and carries the lines out. `drive --help` (flyhigh-vm-drive) lists what it
# takes. Prints JSON.
drive() {
	guest "$GUEST_BUILD/flyhigh-vm-drive" "$@"
}

# Runs command lines as one reply and keeps what happened as $RESULTS/$1.json.
# $1: a name for the reply. The rest goes to `flyhigh-vm-drive reply`.
reply() {
	local name="$1"
	shift
	drive reply "$@" >"$RESULTS/$name.json" || fail "the reply \"$name\" could not be run"
}

# Whether the jq test $2 holds for the reply kept as $1.
holds() {
	jq -e "$2" "$RESULTS/$1.json" >/dev/null
}

# Waits until the live map of the app $1 has stopped changing, for at most ten seconds. A
# window that is still opening moves its controls, and a reply that names one then fails
# because the control changed after the map was read.
map_settles() {
	local last="" now tries=0
	while :; do
		now="$(drive map --app "$1" 2>/dev/null | jq -c '[.elements[] | [.role, .name, .frame]]' || true)"
		[ -z "$now" ] || [ "$now" != "$last" ] || return 0
		last="$now"
		tries=$((tries + 1))
		[ "$tries" -lt 25 ] || return 1
		sleep 0.4
	done
}

# Brings an app to the front, as a click on its Dock icon does, and waits until it is there.
# $1: the process's name. Opening an app does not always do this: macOS may leave the front to
# the app that was chosen last, and the new window then opens behind another app's.
guest_front() {
	guest /usr/bin/osascript -e "tell application \"System Events\" to set frontmost of process \"$1\" to true" >/dev/null
	in_front() {
		[ "$(guest /usr/bin/osascript -e 'tell application "System Events" to get name of first process whose frontmost is true')" = "$1" ]
	}
	within 5 in_front "$1" || fail "$1 did not come to the front"
}

# Opens TextEdit with one document and nothing left of an earlier run: an empty document, or
# the file given as $1. Waits until its window has stopped moving.
textedit_fresh() {
	guest_quit TextEdit
	gone() { ! guest /usr/bin/pgrep -qx TextEdit; }
	within 5 gone || fail "TextEdit did not quit"
	# What is typed stays as typed: no capital letters and no corrections, which would also put
	# a suggestion bubble over the text. Set for the guest's user: written for TextEdit alone,
	# the settings did nothing ("replacX" became "Replace").
	guest_sh 'for key in NSAutomaticCapitalizationEnabled NSAutomaticSpellingCorrectionEnabled NSAutomaticPeriodSubstitutionEnabled; do
		defaults write -g "$key" -bool false
	done'
	# TextEdit opens again what it had open when it was ended: -F leaves out its windows, and
	# the document it had not saved is deleted here.
	guest_sh 'rm -rf ~/Library/Containers/com.apple.TextEdit/Data/Library/"Autosave Information"/*'
	guest /usr/bin/open -F -a TextEdit "$@"
	one_document() {
		[ "$(drive map --app TextEdit 2>/dev/null | jq '[.elements[] | select(.role == "textarea")] | length')" = 1 ]
	}
	within 15 one_document || fail "TextEdit did not open one document"
	guest_front TextEdit
	map_settles TextEdit
}

# How many command bars FlyHigh shows, as another app sees them. FlyHigh's other windows (its
# first-run setup, its settings) are not command bars: the bar is told by its window's name,
# "FlyHigh" for the placeholder field and "FlyHigh command bar" for the designed one.
command_bars() {
	guest /usr/bin/osascript -e 'tell application "System Events" to count (windows of application process "FlyHigh" whose name is "FlyHigh" or name is "FlyHigh command bar")' 2>/dev/null || echo 0
}

# Ends an app in the guest by its process name, and does not mind when it is not running.
guest_quit() {
	guest /usr/bin/pkill -x "$1" || true
}

# Closes the notices that stay on screen until somebody closes them, as a person would with a
# notice's own Close. Registering FlyHigh's helper brings one ("App Background Activity"), and
# a check that leaves it up fails the checks after it that look at notifications.
guest_close_notices() {
	guest /usr/bin/osascript -e '
		tell application "System Events" to tell process "NotificationCenter"
			repeat with notice in (groups of scroll area 1 of group 1 of group 1 of window "Notification Center")
				perform (first action of notice whose description is "Close")
			end repeat
		end tell' >/dev/null 2>&1 || true
}

# macOS's record that it asked whether FlyHigh may record the screen ("is requesting to bypass
# the system private window picker"): `write` makes one whose next reminder is in 2099, as the
# guest agent's is; `forget` removes it, so that FlyHigh's next capture brings the question.
# replayd, which keeps the file, holds it in memory and writes it back; `defaults` on the file
# went through cfprefsd, whose copy replayd did not read. replayd ignores SIGTERM, and launchd
# starts it again within a second of SIGKILL (seen in the guest, FLY-53). So it is frozen while
# the file is edited and then killed, so that it writes nothing back, and the replayd that
# launchd starts reads the new file.
screen_recording_record() {
	local file="$GUEST_HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist"
	guest_sh "pkill -STOP -x replayd; true"
	guest /usr/bin/osascript -l JavaScript -e '
		ObjC.import("Foundation")
		function run(argv) {
			const [path, key, mode] = argv
			let all = $.NSMutableDictionary.dictionaryWithContentsOfFile(path)
			if (all.isNil()) all = $.NSMutableDictionary.dictionary
			if (mode === "forget") {
				all.removeObjectForKey(key)
			} else {
				const alerted = $.NSDate.dateWithTimeIntervalSince1970(1796083200) // 1 December 2026
				const record = $.NSMutableDictionary.dictionary
				record.setObjectForKey($(1), "kScreenCaptureAlertableUsageCount")
				record.setObjectForKey(alerted, "kScreenCaptureApprovalLastAlerted")
				record.setObjectForKey(alerted, "kScreenCaptureApprovalLastUsed")
				record.setObjectForKey($.NSDate.dateWithTimeIntervalSince1970(4070908800), "kScreenCapturePrivacyHintDate")
				record.setObjectForKey($(2592000), "kScreenCapturePrivacyHintPolicy")
				all.setObjectForKey(record, key)
			}
			if (!all.writeToFileAtomically(path, true)) throw new Error("could not write " + path)
		}' "$file" "file://$GUEST_APP/" "$1"
	guest_sh "pkill -KILL -x replayd; true"
}

# Whether macOS holds a record for FlyHigh, as $1 says: "yes" or "no".
screen_recording_record_is() {
	local file="$GUEST_HOME/Library/Group Containers/group.com.apple.replayd/ScreenCaptureApprovals.plist" found=no
	guest /usr/bin/plutil -p "$file" 2>/dev/null | grep -qF "\"file://$GUEST_APP/\"" && found=yes
	[ "$found" = "$1" ]
}

# Records the guest's screen for $2 seconds into this check's results as $1 (a .mov file), in the
# background; `recording_ends` waits for it. Every check that records the screen uses these two.
# `screencapture -V <seconds>` ends only on the first frame that arrives after its length, and
# ScreenCaptureKit sends a frame only when the screen changes. The guest's screen is still unless
# a check changes it, so a recording whose length ran out after the last change never ended
# (FLY-75): in the guest, 56 recordings of 4 seconds in 58 were still running 15 seconds later.
# SIGINT did not end one sooner (it took up to two minutes). A menu-bar clock that shows seconds
# ended every recording on time too, but it changes the screen every second for every check; this
# changes it once, only for a recording that has outlived its length.
guest_record() {
	RECORDING="$1" RECORDING_SECONDS="$2" RECORDING_STARTED=$(date +%s)
	guest /usr/sbin/screencapture -x -V "$2" "$GUEST_RESULTS/$1" &
	RECORDER=$!
}

# Waits for the recording that `guest_record` started. When it has not ended 3 seconds after its
# length, the screen was still: a 2-point black panel shows in the bottom-left corner for half a
# second, taking neither the keyboard nor the front (a nonactivating panel of an accessory
# process), and the recording ends on that frame with its file whole. The log says so. Should
# even that not end it within 10 seconds, the recording is stopped and its file is lost; the log
# says that too. Neither fails the check: a recording is evidence, never a step.
recording_ends() {
	local deadline=$((RECORDING_STARTED + RECORDING_SECONDS + 3))
	while kill -0 "$RECORDER" 2>/dev/null && [ "$(date +%s)" -lt "$deadline" ]; do sleep 0.25; done
	if kill -0 "$RECORDER" 2>/dev/null; then
		echo "The recording $RECORDING had not ended 3 s after its length (the screen was still): the screen is changed once to end it."
		guest /usr/bin/osascript -l JavaScript -e '
			ObjC.import("Cocoa")
			$.NSApplication.sharedApplication.setActivationPolicy(1) // accessory: no Dock icon, never in front
			// Borderless (0) and nonactivating (1 << 7), buffered (2), at the status bar level (25).
			const panel = $.NSPanel.alloc.initWithContentRectStyleMaskBackingDefer($.NSMakeRect(0, 0, 2, 2), 128, 2, false)
			panel.level = 25
			panel.ignoresMouseEvents = true
			panel.backgroundColor = $.NSColor.blackColor
			panel.orderFrontRegardless
			$.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.5))
			panel.orderOut($())
			$.NSRunLoop.currentRunLoop.runUntilDate($.NSDate.dateWithTimeIntervalSinceNow(0.1))' >/dev/null ||
			echo "The screen could not be changed to end the recording $RECORDING."
		deadline=$(($(date +%s) + 10))
		while kill -0 "$RECORDER" 2>/dev/null && [ "$(date +%s)" -lt "$deadline" ]; do sleep 0.25; done
	fi
	if kill -0 "$RECORDER" 2>/dev/null; then
		echo "The recording $RECORDING still had not ended: it is stopped, and $RECORDING is lost."
		guest /usr/bin/pkill -KILL -f "screencapture -x -V $RECORDING_SECONDS $GUEST_RESULTS/$RECORDING" || true
		kill "$RECORDER" 2>/dev/null || true
	fi
	wait "$RECORDER" || echo "screencapture reported a failure for the recording $RECORDING."
}

# A step that fails today because FlyHigh is wrong, with the issue that says so. The check goes
# on, and `make vm-test` lists the step as a known failure instead of failing. When the step
# passes, the check fails until this mark is removed: a fixed defect is never left marked.
# $1: the issue. $2: what should hold. The rest: the command that succeeds once it does.
known_failure() {
	local issue="$1" what="$2"
	shift 2
	if "$@"; then
		fail "\"$what\" holds now. Remove its known_failure mark and close $issue."
	fi
	echo "KNOWN FAILURE ($issue): $what" | tee -a "$RESULTS/known-failures.txt"
}

# Runs a command until it succeeds, for at most $1 seconds.
within() {
	local limit="$1" waited=0
	shift
	until "$@"; do
		waited=$((waited + 1))
		[ "$waited" -lt "$((limit * 4))" ] || return 1
		sleep 0.25
	done
}

fail() {
	echo "FAILED: $*" >&2
	exit 1
}
