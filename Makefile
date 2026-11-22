# Lexi Reader. Needs ../pocket-kit next to this repository (and xcodegen for the standalone app).
#   make test      unit tests on the iOS Simulator
#   make app       build and run the standalone app in the simulator
#   make device    build and install the standalone app on a connected iPhone
#   make lexi ARGS="status work/<book> --level B1"   the book preparation tool
SIM ?= iPhone 17
STANDALONE = Standalone/LexiReaderStandalone.xcodeproj
DERIVED = .build/standalone
.PHONY: test app device project lexi icon

test:
	xcodebuild test -scheme pocket-lexi-reader -destination 'platform=iOS Simulator,name=$(SIM)' -derivedDataPath .build/xcode -quiet
	python3 -m py_compile tools/lexi.py

project:
	cd Standalone && xcodegen generate --quiet

app: project
	xcodebuild -project $(STANDALONE) -scheme LexiReaderApp -destination 'platform=iOS Simulator,name=$(SIM)' -derivedDataPath $(DERIVED) -quiet build
	xcrun simctl boot "$(SIM)" 2>/dev/null || true
	open -a Simulator
	xcrun simctl install "$(SIM)" $(DERIVED)/Build/Products/Debug-iphonesimulator/LexiReaderApp.app
	xcrun simctl launch "$(SIM)" $$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' $(DERIVED)/Build/Products/Debug-iphonesimulator/LexiReaderApp.app/Info.plist)

# Free Apple ID: the standalone app takes one of the 3 personal app slots; inside Pocket it takes none.
device: project
	@UDID=$$(xcrun devicectl list devices --hide-default-columns --columns udid --hide-headers 2>/dev/null | head -1 | tr -d ' '); \
	test -n "$$UDID" || (echo "No iPhone connected" && exit 1); \
	xcodebuild -project $(STANDALONE) -scheme LexiReaderApp -destination "platform=iOS,id=$$UDID" -derivedDataPath $(DERIVED) -allowProvisioningUpdates -quiet build && \
	xcrun devicectl device install app --device $$UDID $(DERIVED)/Build/Products/Debug-iphoneos/LexiReaderApp.app

lexi:
	python3 tools/lexi.py $(ARGS)

# Renders the icon and logo from the SVG sources (rsvg-convert from librsvg).
icon:
	rsvg-convert -w 1024 -h 1024 branding/icon.svg -o branding/icon-1024.png
	rsvg-convert -w 1400 branding/logo.svg -o branding/logo.png
	cp branding/icon-1024.png Sources/LexiReader/Resources/Media.xcassets/LexiReaderIcon.imageset/LexiReaderIcon.png
	cp branding/icon-1024.png Standalone/App/Assets.xcassets/AppIcon.appiconset/AppIcon.png
