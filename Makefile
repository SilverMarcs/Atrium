.PHONY: run mac-debug

# Keep the signing choice local to this clone.
TEAM ?= $(shell git config --get diffs.team)
PRODUCTS := $(CURDIR)/build/Mac
APP := $(PRODUCTS)/Debug/DiffsT3.app

run: mac-debug
	@codesign --verify --deep --strict "$(APP)"
	@test "$$(plutil -extract CFBundleIdentifier raw "$(APP)/Contents/Info.plist")" = com.SilverMarcs.DiffsT3
	@job="com.SilverMarcs.DiffsT3.relaunch.$$$$"; \
	launchctl submit -l "$$job" -e "$(CURDIR)/build/relaunch.log" -- /bin/sh -c \
		'/usr/bin/osascript "$$1" "$$2"; /bin/launchctl remove "$$0"' \
		"$$job" "$(CURDIR)/scripts/relaunch.applescript" "$(APP)"

mac-debug:
	@if command -v xcslot >/dev/null; then \
		set -- xcslot xcodebuild --products-to "$(PRODUCTS)"; \
	else \
		set -- xcodebuild -derivedDataPath "$(CURDIR)/build/DerivedData" "SYMROOT=$(PRODUCTS)"; \
	fi; \
	"$$@" -project Atrium.xcodeproj -scheme Atrium -configuration Debug -allowProvisioningUpdates \
		-destination 'platform=macOS' $(if $(TEAM),DEVELOPMENT_TEAM="$(TEAM)") -quiet build
