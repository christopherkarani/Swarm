#!/usr/bin/env bash
# The iPhone apps that `swarm-cli new --app` writes, with `--siri` and with `--voice`:
# their agents are checked and tested. With Xcode, the apps are built too.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
work=$root/.build/check-app
swift build --product swarm-cli
mkdir -p "$work"
check() {
    name=$1; shift
    cd "$work"
    # What was built last time stays.
    if [ -d "$work/$name/Kit/.build" ]; then mv "$work/$name/Kit/.build" "$work/kept"; fi
    rm -rf "$work/$name"
    (cd "$work" && "$root/.build/debug/swarm-cli" new "$name" --app "$@" --swarm "$root")
    if [ -d "$work/kept" ]; then mv "$work/kept" "$work/$name/Kit/.build"; fi
    cd "$work/$name/Kit"
    swift build --build-tests
    # Fails when the App Intents don't fit the agent.
    swift run --skip-build agents check
    swift test --skip-build
    if command -v xcodebuild > /dev/null; then
        cd ..
        xcodebuild -quiet -project $name.xcodeproj -scheme $name -destination "generic/platform=iOS Simulator" \
            -derivedDataPath "$work/derived" -skipMacroValidation CODE_SIGNING_ALLOWED=NO build
        echo "✔ The app builds for iOS"
    fi
}
check Letters --siri
check Kitchen --voice
