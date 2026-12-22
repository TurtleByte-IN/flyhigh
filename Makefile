# FlyHigh's build commands. `make help` lists them.

CONFIGURATION ?= Release
DERIVED := .build/xcode
APP := $(DERIVED)/Build/Products/$(CONFIGURATION)/FlyHigh.app

# Sign with a Developer ID identity when the keychain has one: macOS ties the Screen Recording
# and Accessibility grants to the signature, so a stable identity keeps them across rebuilds.
# Without one the app is signed ad hoc and macOS asks again after every rebuild.
SIGN_IDENTITY ?= $(shell security find-identity -v -p codesigning 2>/dev/null \
	| sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)
ifeq ($(strip $(SIGN_IDENTITY)),)
SIGN_IDENTITY := -
endif

.PHONY: help app run permissions test bench bench-hearing shortcut-check check project clean \
	vm-setup vm-test release

help:
	@echo "make app          build FlyHigh.app ($(APP))"
	@echo "make run          build the app and open it"
	@echo "make permissions  build the app and print what it has been granted, as JSON"
	@echo "make test         run the tests"
	@echo "make bench        run the speed bench; pass options as ARGS='--runs 50'"
	@echo "make bench-hearing  time speech to text on recorded phrases; options as ARGS='--runs 10'"
	@echo "make shortcut-check  build the app and try the shortcut helper on this Mac; ARGS='--help' lists options"
	@echo "make vm-test      run the checks that really click and type, inside a virtual Mac;"
	@echo "                  pass checks and options as ARGS='fixture-typing', ARGS='--help'"
	@echo "make vm-setup     make that virtual Mac's clean state (once per Mac)"
	@echo "make check        what CI runs: module boundaries, tests, app build"
	@echo "make project      generate FlyHigh.xcodeproj to open in Xcode"
	@echo "make release      sign, notarise and publish the version in project.yml; ARGS='--help' lists options"

project:
	@command -v xcodegen >/dev/null || { echo "XcodeGen is missing. Install it: brew install xcodegen"; exit 1; }
	xcodegen generate --quiet

app: project
	xcodebuild -project FlyHigh.xcodeproj -scheme FlyHigh -configuration $(CONFIGURATION) \
		-derivedDataPath $(DERIVED) -destination 'platform=macOS,arch=arm64' -quiet \
		CODE_SIGN_IDENTITY="$(SIGN_IDENTITY)" build
	@echo "Built $(APP), signed as: $(SIGN_IDENTITY)"

run: app
	open $(APP)

# Launched through `open`, so macOS answers for FlyHigh itself. Run straight from a terminal, the
# binary would report the terminal's permissions instead.
permissions: app
# The app answers and exits faster than `open -W` can attach to it, so wait for the answer itself.
	@out=$$(mktemp) && open -n --stdout "$$out" $(APP) --args --permissions \
		&& for try in $$(seq 50); do [ -s "$$out" ] && break; sleep 0.1; done \
		&& cat "$$out" && rm -f "$$out"

test:
	swift test

bench:
	swift build -c release --product flyhigh-fixture
	swift build -c release --product flyhigh-bench
	.build/release/flyhigh-bench $(ARGS)

# Plays the recordings under Tests/HearingTests/Samples to the Hearing module. No microphone,
# no screen, no input: the Mac can be used while it runs.
bench-hearing:
	swift build -c release --product flyhigh-bench
	.build/release/flyhigh-bench hearing $(ARGS)

# Switches the helper on, starts and kills the app and the helper, and asks the system who holds
# the shortcut after each step. Posts no input unless asked to with ARGS='--press simulated'.
shortcut-check: app
	swift build -c release --product flyhigh-shortcut-check
	.build/release/flyhigh-shortcut-check --app $(APP) $(ARGS)

# The only way to run a check that posts real input: nothing reaches the Mac this runs on.
# What the virtual Mac is and cannot do: Scripts/vm-lib.sh.
vm-setup:
	Scripts/vm-setup $(ARGS)

vm-test:
	Scripts/vm-test $(ARGS)

check:
	Scripts/check-boundaries
	$(MAKE) test
	$(MAKE) app

# Signs with Developer ID, notarises, staples and publishes a GitHub release. The notary key is
# read from Doppler and kept in a private temporary file for the run only. The values in Doppler's
# project flyhigh, config prd, are references to project gommit, config prd.
release:
	doppler run --project flyhigh --config prd -- Scripts/release $(ARGS)

clean:
	rm -rf .build FlyHigh.xcodeproj
