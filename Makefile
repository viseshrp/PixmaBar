.PHONY: build test bundle release-archive install run clean

DEV_DIR := $(shell xcode-select -p 2>/dev/null)
CLT_FRAMEWORKS := /Library/Developer/CommandLineTools/Library/Developer/Frameworks
CLT_DEV_LIB := /Library/Developer/CommandLineTools/Library/Developer/usr/lib
CLT_HELPER := /Library/Developer/CommandLineTools/usr/libexec/swift/pm/swiftpm-testing-helper

build:
	swift build

test:
	@set -e; \
	if echo "$(DEV_DIR)" | grep -q "CommandLineTools"; then \
		echo "==> Running Swift Testing suite via Command Line Tools..."; \
		swift build --product PixmaBarPackageTests \
			-Xswiftc -F -Xswiftc "$(CLT_FRAMEWORKS)" \
			-Xlinker -F -Xlinker "$(CLT_FRAMEWORKS)" \
			-Xlinker -rpath -Xlinker "$(CLT_FRAMEWORKS)" \
			-Xlinker -rpath -Xlinker "$(CLT_DEV_LIB)" \
			-Xlinker -rpath -Xlinker /Library/Developer/CommandLineTools/usr/lib; \
		BIN_DIR="$$(swift build --show-bin-path)"; \
		DYLD_FALLBACK_LIBRARY_PATH="$(CLT_DEV_LIB)" "$(CLT_HELPER)" --test-bundle-path "$${BIN_DIR}/PixmaBarPackageTests.xctest/Contents/MacOS/PixmaBarPackageTests" --testing-library swift-testing; \
	else \
		echo "==> Running Swift Testing suite via Xcode..."; \
		swift test --parallel; \
	fi

bundle:
	chmod +x Scripts/package_app.sh
	./Scripts/package_app.sh

release-archive:
	chmod +x Scripts/package_app.sh Scripts/package_release.sh
	./Scripts/package_release.sh

install: bundle
	rm -rf /Applications/PixmaBar.app
	ditto dist/PixmaBar.app /Applications/PixmaBar.app
	mkdir -p ~/.local/bin
	install -m 755 dist/pixmabar ~/.local/bin/pixmabar
	@echo "Installed /Applications/PixmaBar.app and ~/.local/bin/pixmabar"

run: bundle
	open dist/PixmaBar.app

clean:
	swift package clean
	rm -rf dist
