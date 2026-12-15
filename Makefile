export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.tmp/modules
SPM := --cache-path .tmp/swiftpm --config-path .tmp/config --security-path .tmp/security
.PHONY: check test bundle prepare

check: test bundle

prepare:
	@mkdir -p .tmp/modules

test: prepare
	swift test $(SPM)

bundle: prepare
	swift build -c release $(SPM)
	plutil -lint Resources/Info.plist
	@set -eu; \
	dir=$$(mktemp -d .tmp/build.XXXXXXXX); \
	app="$$dir/DiskAudit.app"; \
	mkdir -p "$$app/Contents/MacOS" "$$app/Contents/Resources" "$$dir/DiskAudit.iconset"; \
	cp Resources/Info.plist "$$app/Contents/Info.plist"; \
	if [ -n "$${DISKAUDIT_PROFILE:-}" ]; then \
		test -f "$$DISKAUDIT_PROFILE"; test ! -L "$$DISKAUDIT_PROFILE"; \
		install -m 600 "$$DISKAUDIT_PROFILE" "$$app/Contents/Resources/LocalProfile.json"; \
		swiftc -swift-version 6 Sources/AuditCore/AuditError.swift Sources/AuditCore/Profile.swift Tools/ValidateProfile.swift -o "$$dir/validate"; \
		"$$dir/validate" "$$app/Contents/Resources/LocalProfile.json"; \
		echo "Private profile included. Keep this app local."; \
	fi; \
	cp .build/release/DiskAudit "$$app/Contents/MacOS/DiskAudit"; \
	swift Tools/Icon.swift "$$dir/DiskAudit.iconset"; \
	iconutil -c icns "$$dir/DiskAudit.iconset" -o "$$app/Contents/Resources/DiskAudit.icns"; \
	codesign --force --options runtime --timestamp=none --sign - "$$app"; \
	codesign --verify --strict --deep --verbose=2 "$$app"; \
	echo "Staged $$app"
