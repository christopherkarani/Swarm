# Swarm Release Checklist

## Goal

Publish a `Swarm` GitHub tag that downstream users can resolve and build without any sibling local checkouts.

## Agent-Owned Steps

1. Update release notes and `CHANGELOG.md`: move the `Unreleased` entries under the new version heading and add its compare link.
2. Verify `Package.swift` uses the intended published dependency graph for remote consumers.
3. Run local parity verification:
   - `swift build`
   - `swift test --no-parallel`
   - `swift test --no-parallel --filter HiveSwarmTests`
   - `swift run SwarmCapabilityShowcase matrix`
   - `cd Examples/CodeReviewer && swift test`
4. Run docs verification if the Node toolchain is installed:
   - `npm ci`
   - `npm run docs:build`
   - `SWARM_CORE_ONLY=1 swift test --package-path Examples/CodeReviewer`
5. Run remote-only verification:
   - `scripts/ci/verify-remote-release.sh`
6. Confirm no compiler warnings or errors appear in the release build logs.
7. Smoke-test consumption from a clean external package after tagging.

## User-Owned Steps

1. Push the release branch to GitHub.
2. Create and push the SemVer tag.
3. Publish the GitHub release entry and release notes.
4. **MiniLM embedding asset (download-on-demand):** Swarm does not bundle
   `minilm-l6-v2.mlpackage`. For a release that should serve real semantic
   embeddings:
   1. Build / export `minilm-l6-v2.mlpackage` (all-MiniLM-L6-v2 via coremltools).
   2. Zip it as `minilm-l6-v2.mlpackage.zip`.
   3. Attach the zip to a GitHub release whose tag matches
      `EmbeddingModelCatalog.releaseTag` (`embedding-minilm-l6-v2`) on
      `https://github.com/christopherkarani/Swarm`, **or** attach it to the
      current Swarm SemVer tag and update `EmbeddingModelCatalog.defaultSourceURL`.
   4. Compute `shasum -a 256 minilm-l6-v2.mlpackage.zip` and replace
      `EmbeddingModelCatalog.expectedSHA256` with that lowercase hex digest.
   5. Tag / ship the constant update so clients verify the published asset.

   Until then, the placeholder SHA-256 in source makes `ensureModelAvailable()`
   throw without a download unless the caller passes their own source URL and
   digest. When you publish the asset, also update the notes that say no default
   model is published (`docs/guide/getting-started.md`,
   `docs/reference/front-facing-api.md`, `docs/reference/api-catalog.md`, and the
   DocC comments that mention it).

## Pre-Tag Gate

- Working tree is intentional and reviewed.
- `swift build` passes.
- `swift test --no-parallel` passes.
- `swift run SwarmCapabilityShowcase matrix` passes.
- `swift test` passes from `Examples/CodeReviewer`.
- If docs or public examples changed, `npm run docs:build` passes after `npm ci`.
- `SWARM_CORE_ONLY=1 swift test --package-path Examples/CodeReviewer` passes for core-only example resolution.
- `scripts/ci/verify-remote-release.sh` passes.
- README/examples still match the public package interface.
- If `Swarm` depends on newer published internal tags, those upstream tags already exist.

## Docs Verification

The documentation site is VitePress-backed. The CI docs job runs:

```bash
npm ci
npm run docs:build
```

The built site is written to `docs/.vitepress/dist`. For local editing:

```bash
npm run docs:dev
npm run docs:preview
```

## Optional Demos

Demo executables are not part of the default package graph. Opt into them with
`SWARM_INCLUDE_DEMO=1`:

```bash
SWARM_INCLUDE_DEMO=1 swift build
SWARM_INCLUDE_DEMO=1 swift run SwarmDemo
SWARM_INCLUDE_DEMO=1 swift build --traits MCP --product SwarmMCPServerDemo
SWARM_INCLUDE_DEMO=1 swift run --traits MCP SwarmMCPServerDemo
```

## Live Smoke Requirements

`swift run SwarmCapabilityShowcase smoke` may exit successfully when live smoke
scenarios are skipped. For a release smoke pass, run on a host where Apple
Foundation Models are available and confirm the summary row says
`passed live-provider-smoke`:

```bash
swift run SwarmCapabilityShowcase smoke  # requires Foundation Models on host
```

## Environment Variables

| Variable | Used By | Required For | Notes |
|---|---|---|---|
| `SWARM_INCLUDE_DEMO=1` | `Package.swift` | Demo executable build/run | Enables `SwarmDemo` and `SwarmMCPServerDemo`. |
| Foundation Models availability | Capability showcase | Live provider smoke | Skips when system model is unavailable. |
| `SWARM_RUN_LIVE_FOUNDATION_MODELS_TESTS=1` | Live Foundation Models tests | Apple on-device live tests | Live-only; not required for default CI. |
| `SWARM_RUN_SWIFTDATA_TESTS=1` | SwiftData memory/session tests | SwiftData-backed persistence checks | Apple-platform focused; default tests may skip based on environment. |
| `TAVILY_API_KEY` | Built-in web search tool | Live Tavily search | Not required for deterministic tests. |
| `AISTACK_USE_LOCAL_DEPS=0` | Release verification script | Remote dependency graph proof | Ensures sibling checkouts are not required. |

## API catalog refresh

`docs/reference/api-catalog.md` is exhaustive and hand-maintained. Refresh the
header source-file counts with:

```bash
scripts/ci/refresh-api-catalog-header.sh
```

That script does not regenerate rows. After public API changes, update the
affected high-risk rows by hand and keep `DocumentationFreshnessTests` green.

## Tagging Sequence

1. Finalize the dependency graph in `Package.swift`.
2. Run `scripts/ci/verify-remote-release.sh`.
3. Tag `Swarm`.
4. Publish the GitHub release.
5. Only after that, update `Colony` to the exact new `Swarm` tag.
