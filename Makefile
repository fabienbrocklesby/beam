.PHONY: ghostty app debug run format lint test ios phone check bench launch dmg clean

SWIFT_PATHS = Package.swift Sources Tests scripts

# libghostty from the pinned submodule. Slow (minutes); only needed after a bump.
ghostty:
	scripts/build-ghostty.sh

app:
	scripts/bundle.sh release

debug:
	scripts/bundle.sh debug

run: app
	build/Beam.app/Contents/MacOS/Beam

format:
	swift format format --in-place --recursive --parallel $(SWIFT_PATHS)

lint:
	swift format lint --strict --recursive --parallel $(SWIFT_PATHS)
	scripts/lint-text.sh

# Warnings are errors for every target (see Package.swift).
test:
	swift test

# What a phone is built from, compiled for iOS, so nothing only a Mac has
# gets into it. In a build folder of its own, which leaves the Mac's alone.
ios:
	swift build --target BeamProtocol --target BeamTerminal --target BeamRenderer --triple arm64-apple-ios \
		--sdk "$$(xcrun --sdk iphoneos --show-sdk-path)" --scratch-path .build/ios

# The iPhone app (ios/Beam.xcodeproj), built for a device without signing, so
# a commit compiles it as the phone runs it. In a build folder of its own.
phone:
	xcodebuild -project ios/Beam.xcodeproj -scheme Beam -configuration Release -destination 'generic/platform=iOS' \
		-derivedDataPath build/ios -quiet CODE_SIGNING_ALLOWED=NO build

# Everything a commit must pass. The pre-commit hook runs the fast half.
check: lint test ios phone app
	scripts/budget.sh

bench: app
	scripts/bench.sh

launch: app
	scripts/launch.sh

# build/Beam-<version>.dmg: the app and an Applications link, laid out. Built
# ad hoc whatever identity signs local builds (see scripts/bundle.sh).
dmg: export BEAM_CODESIGN_IDENTITY =
dmg: app
	scripts/dmg.sh

clean:
	rm -rf .build build
