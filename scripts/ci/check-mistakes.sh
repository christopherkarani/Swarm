#!/usr/bin/env bash
# Checks what the compiler says about each file in Tests/Mistakes.
#
#   accept-*.swift  must compile.
#   stop-*.swift    must fail, with an error on the marked line that contains the marked text:
#                     // ERROR: …     one of Swarm's own errors, with no error from Swift beside it
#                     // SWIFT: …     an error from Swift itself
#                     // ANYWHERE: …  an error whose line can't be controlled yet
#
# Run `swift build` first. Pass part of a file name to check only those files.
set -uo pipefail
cd "$(dirname "$0")/../.."
products=$(dirname "$(find -L .build -name 'Swarm.swiftmodule' -not -path '*/Intermediates*' | head -1)")
plugin=$(find -L .build -type f -name 'SwarmMacros*' -perm -u+x -not -name '*.*' -not -path '*Intermediates*' | head -1)
if [[ -z "$products" || -z "$plugin" ]]; then echo "Run swift build first"; exit 2; fi
export products plugin

check() {
    file=$1 name=$(basename "$1" .swift)
    output=$(swiftc -typecheck -parse-as-library -swift-version 6 -diagnostic-style llvm -I "$products" \
        -load-plugin-executable "$plugin#SwarmMacros" Tests/Mistakes/Prelude.swift "$file" 2>&1)
    status=$?
    errors=$(grep -E '^[^ ]+:[0-9]+:[0-9]+: error: ' <<<"$output" | sort -u)
    if [[ $name == accept-* ]]; then
        [[ $status == 0 ]] && return 0
        echo "✘ $name should compile:"; echo "$errors" | head -3; return 1
    fi
    [[ $status != 0 ]] || { echo "✘ $name compiled, and it should not"; return 1; }
    marked=$(grep -nE '// (ERROR|SWIFT|ANYWHERE): ' "$file" | head -1)
    line=${marked%%:*} kind=$(sed -E 's#.*// (ERROR|SWIFT|ANYWHERE): .*#\1#' <<<"$marked") text=$(sed -E 's|.*// [A-Z]+: ?||' <<<"$marked")
    [[ $kind == ANYWHERE ]] && place=$output || place=$(grep -F "$name.swift:$line:" <<<"$errors")
    if ! grep -qF -- "$text" <<<"$place"; then echo "✘ $name, line $line, should say \"$text\":"; echo "$errors" | head -4; return 1; fi
    if [[ $kind == ERROR ]] && grep -qv "(from macro '" <<<"$errors"; then echo "✘ $name also gives an error from Swift:"; echo "$errors"; return 1; fi
}
export -f check

files=(Tests/Mistakes/*"${1:-}"*.swift)
files=("${files[@]/Tests\/Mistakes\/Prelude.swift/}")
if printf '%s\n' "${files[@]}" | grep . | xargs -P "$(nproc 2>/dev/null || echo 4)" -I{} bash -c 'check {}'; then
    echo "All $(printf '%s\n' "${files[@]}" | grep -c .) files give the right result"
else
    exit 1
fi
