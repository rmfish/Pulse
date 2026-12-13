#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

sdk="$(xcrun --sdk macosx --show-sdk-path)"
sdk_version="$(xcrun --sdk macosx --show-sdk-version)"
if [[ "$sdk_version" != 26.* ]]; then
    sdk="$(dirname "$sdk")/MacOSX26.sdk"
fi
if [[ ! -d "$sdk" ]]; then
    printf 'macOS 26 SDK is required. Select an Xcode 26 toolchain.\n' >&2
    exit 1
fi

sign_identity="${PULSE_SIGN_IDENTITY:-}"
if [[ -z "$sign_identity" ]]; then
    identities="$(security find-identity -v -p codesigning)"
    identity_count="$(printf '%s\n' "$identities" | awk '/^[[:space:]]*[0-9]+\)/ { count++ } END { print count+0 }')"
    case "$identity_count" in
        1) sign_identity="$(printf '%s\n' "$identities" | awk '/^[[:space:]]*[0-9]+\)/ { print $2 }')" ;;
        0)
            sign_identity="-"
            printf 'No code-signing identity found. Ad hoc builds may prompt again for Keychain access.\n' >&2
            ;;
        *)
            printf 'Multiple code-signing identities found. Set PULSE_SIGN_IDENTITY to the same identity for each build.\n' >&2
            exit 1
            ;;
    esac
fi

mkdir -p dist
binary="$(mktemp "$PWD/dist/.pulse.XXXXXX")"
trap 'if [[ -f "$binary" ]]; then unlink "$binary"; fi' EXIT
swift_flags="${PULSE_SWIFT_FLAGS:--O}"
swiftc="${PULSE_SWIFTC:-$(xcrun --find swiftc)}"
SDKROOT="$sdk" "$swiftc" -sdk "$sdk" -swift-version 6 -target "$(uname -m)-apple-macosx26.0" \
    -parse-as-library $swift_flags Sources/Pulse/*.swift -o "$binary"

app="$PWD/dist/Pulse.app"
mkdir -p "$app/Contents/"{MacOS,Resources}
cp Resources/Info.plist "$app/Contents/Info.plist"
cp Resources/Pulse.icns "$app/Contents/Resources/Pulse.icns"
mv "$binary" "$app/Contents/MacOS/Pulse"
codesign --force --sign "$sign_identity" --timestamp=none "$app"
codesign --verify --strict "$app"
printf 'Built %s\n' "$app"
