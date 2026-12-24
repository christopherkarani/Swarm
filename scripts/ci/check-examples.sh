#!/usr/bin/env bash
# Builds the examples and runs their scripted demos and tests, which need no
# network and no model.
#
# usage: check-examples.sh [lean|integrations] [build folder]
#
# The examples share one build folder, so Swarm is compiled once.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT_DIR"

GROUP="${1:-lean}"
SCRATCH="${2:-.build/examples-$GROUP}"

demo() {
  local name="$1"
  shift
  echo "check-examples: $name"
  swift run --package-path "Examples/$name" --scratch-path "$SCRATCH" "$name" "$@"
}

case "$GROUP" in
  lean)
    demo OnDeviceChat --demo
    demo JobAsProduct --demo
    demo VoiceAgent --demo "Hello there."
    demo CodeReviewer README.md
    echo "check-examples: ChatScreen"
    swift test --package-path Examples/ChatScreen --scratch-path "$SCRATCH"
    ;;
  integrations)
    demo MultiAgentPipeline --demo
    demo WaxChat --demo
    ;;
  *)
    echo "usage: check-examples.sh [lean|integrations] [build folder]" >&2
    exit 2
    ;;
esac
echo "check-examples: PASS"
