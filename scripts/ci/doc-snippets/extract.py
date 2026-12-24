"""Writes each ```swift block of the user docs to its own file.

usage: extract.py <repo root> <output folder>

Skipped blocks:
  - package manifests (`.package(…)`, `.product(name: …)`)
  - blocks for a product behind a trait (SwarmMCP, SwarmOpenTelemetry)
  - blocks after a line such as `<!-- not compiled: signatures only -->`, or
    `<!-- not compiled on Linux -->` when this runs on Linux

A block after `<!-- continues -->` is compiled together with the one before it.
"""

import pathlib
import re
import sys

MANIFEST = re.compile(r"^\s*\.package\(|\.product\(name|^let package|^dependencies:", re.M)
TRAIT = re.compile(r"SwarmMCP|SwarmOpenTelemetry|OpenTelemetryApi")


def documents(repo):
    yield repo / "README.md"
    yield repo / "USING_SWARM.md"
    yield repo / "docs/index.md"
    yield from sorted((repo / "docs/guide").glob("*.md"))
    yield repo / "docs/reference/front-facing-api.md"


def main():
    repo, out = map(pathlib.Path, sys.argv[1:3])
    out.mkdir(parents=True, exist_ok=True)
    written = skipped = 0
    for document in documents(repo):
        lines = document.read_text().splitlines()
        name = re.sub(r"[^A-Za-z0-9]+", "_", str(document.relative_to(repo).with_suffix("")))
        index = 0
        previous = ""
        while index < len(lines):
            if not re.match(r"\s*```swift\s*$", lines[index]):
                index += 1
                continue
            end = index + 1
            while lines[end].strip() != "```":
                end += 1
            body = "\n".join(lines[index + 1 : end])
            before = next((line for line in reversed(lines[:index]) if line.strip()), "")
            left_out = "<!-- not compiled" in before
            if "<!-- not compiled on Linux" in before:
                left_out = sys.platform.startswith("linux")
            if left_out or MANIFEST.search(body) or TRAIT.search(body):
                skipped += 1
            else:
                # The line directive makes the compiler name the document.
                imports = "import Foundation\nimport Swarm\nimport DocPrelude\n"
                location = f'#sourceLocation(file: "{document.relative_to(repo)}", line: {index + 2})\n'
                previous = (previous if "<!-- continues" in before else "") + location + body + "\n"
                (out / f"{name}_L{index + 1:04d}.swift").write_text(imports + previous)
                written += 1
            index = end + 1
    print(f"{written} snippets to compile, {skipped} skipped")


main()
