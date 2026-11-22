# Module tests run on the iOS Simulator (modules are iOS-only).
# Needs ../pocket-kit next to this repository.
SIM ?= iPhone 17
.PHONY: test

test:
	xcodebuild test -scheme pocket-margin -destination 'platform=iOS Simulator,name=$(SIM)' -quiet
