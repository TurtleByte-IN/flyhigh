# shellcheck shell=bash disable=SC2034
# Shared by Scripts/vm-setup, Scripts/vm-test and the checks in Scripts/vm-checks. Sourced, not run.
# What the virtual Mac is and why it is built this way: AGENTS.md, "Checks that really click and type".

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
guest_keys() {
	"$VM_KEYS" "$VM_VNC_URL" "$@"
}

# Saves a picture of the guest's screen into this check's results. $1: a name without extension.
guest_screenshot() {
	guest /usr/sbin/screencapture -x "$GUEST_RESULTS/$1.png"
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
