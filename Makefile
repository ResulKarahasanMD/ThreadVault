.PHONY: check build test app resolve xcodegen clean

# Gate between phases: green build + tests + macOS app compile.
check: build test app

build:
	swift build

test:
	swift test

resolve:
	swift package resolve

xcodegen:
	cd Apps/ThreadVaultMac && xcodegen generate

app: xcodegen
	xcodebuild \
		-project Apps/ThreadVaultMac/ThreadVaultMac.xcodeproj \
		-scheme ThreadVaultMac \
		-destination 'platform=macOS' \
		-derivedDataPath .build/DerivedData \
		CODE_SIGNING_ALLOWED=NO \
		build

clean:
	swift package clean
	rm -rf .build/DerivedData Apps/ThreadVaultMac/ThreadVaultMac.xcodeproj
