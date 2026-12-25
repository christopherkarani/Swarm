#!/usr/bin/env bash
# Compiles every Swift block in the user docs against a debug build of Swarm.
#
# usage: check-doc-snippets.sh [build folder]   (default: .build)
#
# Run `swift build` or `swift test` first. To leave a block out, put
# `<!-- not compiled: <reason> -->` on the line before it.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT_DIR"

BUILD="${1:-.build}/debug"
HERE="scripts/ci/doc-snippets"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

MACROS="$BUILD/SwarmMacros-tool"
MODULES="$BUILD/Modules"
if [[ ! -e "$MACROS" ]]; then
  # Swift 6.4's build system on macOS uses other names.
  MACROS="$BUILD/SwarmMacros"
  MODULES="$BUILD"
fi
if [[ ! -x "$MACROS" || ! -e "$MODULES/Swarm.swiftmodule" ]]; then
  echo "check-doc-snippets: no debug build in $BUILD; run swift build first" >&2
  exit 1
fi

export FLAGS="-swift-version 6 -I $MODULES -I $WORK -load-plugin-executable $MACROS#SwarmMacros"
if [[ "$(uname)" == "Darwin" ]]; then
  FLAGS="$FLAGS -sdk $(xcrun --show-sdk-path) -target $(uname -m)-apple-macosx26.0"
fi

# shellcheck disable=SC2086
swiftc -emit-module -module-name DocPrelude -parse-as-library $FLAGS \
  -emit-module-path "$WORK/DocPrelude.swiftmodule" "$HERE/DocPrelude.swift"
python3 "$HERE/extract.py" "$ROOT_DIR" "$WORK/snippets"

check() {
  local file="$1" folder
  folder="${file%.swift}"
  mkdir -p "$folder"
  # Top-level code is allowed only in a file called main.swift.
  mv "$file" "$folder/main.swift"
  # -emit-sil also finds uninitialized properties, which -typecheck misses.
  # shellcheck disable=SC2086
  if ! swiftc -emit-sil -o /dev/null $FLAGS "$folder/main.swift" > "$folder/log" 2>&1; then
    echo "FAILED: $(basename "$folder")"
    grep -E "error:" "$folder/log" | grep -v '`- error:\||-' | sort -u | head -5
    return 1
  fi
}
export -f check

if ! find "$WORK/snippets" -name '*.swift' -print0 | sort -z \
  | xargs -0 -n 1 -P "$(getconf _NPROCESSORS_ONLN)" bash -c 'check "$1"' _; then
  echo "check-doc-snippets: FAIL" >&2
  exit 1
fi
echo "check-doc-snippets: PASS"
