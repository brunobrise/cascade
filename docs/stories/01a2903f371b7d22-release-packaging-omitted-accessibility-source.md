---
date: 2026-12-19
type: failure
status: validated
evidence_links:
  - ../../tools/package.sh
  - ../../tests/test_packaging.py
  - https://github.com/brunobrise/cascade/actions/runs/50463514292
  - https://github.com/brunobrise/cascade/actions/runs/50542854769
---

# Release Packaging Omitted WindowAccessibility Source

## Summary and impact

The v0.29.2 and v0.29.3 tags exist, but neither produced a GitHub release. Both Release workflows
failed in `make dist` while linking the dual-architecture CLI. `make test` and local `make build`
passed because the Makefile included `WindowAccessibility.m`; the distribution script maintained a
separate hand-written `CORE_SOURCES` list that did not.

## Evidence

- Run `50463514292` (v0.29.2) and run `50542854769` (v0.29.3) both failed at
  `Build Dual-Architecture Binaries & DMG Installers` in `make dist`.
- The linker reported undefined `_CascadeAccessibilityApplicationReadBudget`,
  `_CascadeAccessibilityCollectorJoinTimeout` and the other `Cascade*` symbols from
  `WindowAccessibility.m`.
- `tools/package.sh` was missing `$ROOT_DIR/src/WindowAccessibility.m` in `CORE_SOURCES`, so the CLI
  and app bundles for all architectures were built without it.
- Adding `tests/test_packaging.py` failed with
  `tools/package.sh omits: ['WindowAccessibility.m']`; after adding the source to `CORE_SOURCES`,
  the test passed and a local `make dist` produced all eight assets.

## Root cause

The accessibility hardening work added the new `WindowAccessibility.m` source to the Makefile targets
but did not add it to the distribution script's independently maintained source list. The normal build
and test paths used the Makefile, so the omission was invisible until the release workflow built the
universal/arm64/x86_64 distributables.

## What helped

Running the release workflow and reading the failed step's linker output exposed the missing source
immediately. A source-list consistency test then turned the manual omission into a failing test.

## Corrective actions

| Action | Owner | Status |
| --- | --- | --- |
| Add `WindowAccessibility.m` to `tools/package.sh` `CORE_SOURCES` so CLI and app bundles include it for every architecture | Cascade maintainers | Implemented |
| Add `tests/test_packaging.py` asserting that every `src/*.m` file appears in the distribution script, and run it from `make test` | Cascade maintainers | Implemented, passing |
| Verify a local `make dist` produces all DMG, tarball, zip and checksum artifacts | Cascade maintainers | Verified |
| Publish the next patch release only after its release workflow completes successfully | Cascade maintainers | Follow-up for the next tag |

## Prevention guidance

- `make test` alone does not validate the distribution source list. Run `make dist` before tagging,
  or rely on the added `test_packaging.py` guard.
- When adding a source file, update both the Makefile object targets and every hand-written source list
  in `tools/package.sh`.
- Distinguish a tag from a release: the tag can exist with no published GitHub release or assets.

## Follow-up validation

`python3 tests/test_packaging.py` passes, `make test` passes, and the local `make dist` completed with
all eight distribution artifacts. The remaining check is a successful GitHub Release workflow for the
next patch tag.

## Timeline

- 2026-12-19 22:37: v0.29.3 release workflow failed linking `WindowAccessibility` symbols.
- 2026-12-19 22:38: Found the source missing from `tools/package.sh`; confirmed v0.29.2 failed the same way.
- 2026-12-19 22:39: Added the failing packaging test, fixed `CORE_SOURCES`, and built all artifacts locally.
