#!/usr/bin/env bash
# The iPhone app that `swarm-cli new --app` writes: its agent is checked and tested. With Xcode, the app is built too.
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$PWD
work=$root/.build/check-app
swift build --product swarm-cli
mkdir -p "$work"
# What was built last time stays.
if [ -d "$work/Letters/Kit/.build" ]; then mv "$work/Letters/Kit/.build" "$work/kept"; fi
rm -rf "$work/Letters"
(cd "$work" && "$root/.build/debug/swarm-cli" new Letters --app --swarm "$root")
if [ -d "$work/kept" ]; then mv "$work/kept" "$work/Letters/Kit/.build"; fi
cd "$work/Letters/Kit"
swift build --build-tests
# Fails when the App Intents don't fit the agent.
swift run --skip-build agents check
swift test --skip-build
if command -v xcodebuild > /dev/null; then
    cd ..
    xcodebuild -quiet -project Letters.xcodeproj -scheme Letters -destination "generic/platform=iOS Simulator" \
        -derivedDataPath "$work/derived" -skipMacroValidation CODE_SIGNING_ALLOWED=NO build
    echo "✔ The app builds for iOS"
fi
