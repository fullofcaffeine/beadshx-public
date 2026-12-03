# BeadsHX build commands

Use the `npm` commands in this document for BeadsHX work. The inherited
Makefile still builds and tests the unchanged upstream program. It is not the
BeadsHX command authority.

Each BeadsHX command is non-interactive. It writes one JSON result to standard
output. Human-readable tool output goes to the ignored
`build/evidence/commands/<command>.log` file.

```json
{"schemaVersion":1,"command":"build","status":"pass","exitCode":0,"log":"build/evidence/commands/build.log"}
```

A failed command uses `status: "fail"`, records the nonzero exit code, and
returns that same exit code to the caller.

## Command reference

| Command | Purpose |
| --- | --- |
| `npm run setup:haxe` | Install the exact Haxe, Lix, and haxe.go inputs. |
| `npm run bootstrap` | Verify locks and policy, generate Go, build the development binary, and run the bootstrap checks. |
| `npm run generate` | Generate disposable Go source from authored Haxe. |
| `npm run build` | Format, test, and compile the generated Go module. |
| `npm run build:oracle` | Build the pinned upstream `bd` oracle in a temporary Git worktree and write its [build manifest](#upstream-oracle-build-manifest). |
| `npm run inventory:commands` | Regenerate the complete pinned v1.2.1 command, flag, and source-obligation inventory. |
| `npm run test:inventory` | Rebuild the inventory in clean Linux profiles and reject drift or incomplete coverage. |
| `npm run test:output-contracts` | Validate the pinned command inventory, inherited upstream JSON corpus, and explicit compatibility gaps. |
| `npm run test:error-contracts` | Validate the profile-scoped exit observations, external error classes, diagnostic routes, explicit execution gaps, and the typed diagnostic codes of the candidate. |
| `npm run test:storage-contracts` | Validate command capability ownership, backend transaction boundaries, and the source-derived direct-SQL census. |
| `npm run test:schema-migrations` | Validate the two migration lanes, repair graph, semantic reversibility, and generated test-pair closure. |
| `npm run schema:migration-pairs` | Generate the 128 pinned migration test pairs as JSON without changing a database. |
| `npm run test:compatibility-manifest` | Validate the compatibility manifest against its schema, the pinned inventories, its evidence and the parser's command registry, compare the generated report, and run the negative fixtures. |
| `npm run test:focused` | Run the focused bootstrap, toolchain rejection, and data-safety tests, and the [domain contract tests through haxe.go](#domain-contract-tests-through-haxego). |
| `npm run test:generated` | Regenerate Go and detect byte drift against the committed ownership fixture. |
| `npm run test:identity` | Reject upstream impersonation, identity drift, or an early `bd` alias. |
| `npm run test:caf-intent` | Validate the unselected, non-executing Caf provider intent and reject observed facts. |
| `npm run test:parity` | Compare development identities and the current embedded read-only command corpus. See the [preview coverage limits](readonly-preview.md). |
| `npm test` | Run the complete current BeadsHX bootstrap, oracle, and identity-parity suite. |
| `npm run ci:local` | Run the same seven repository lanes that GitHub Actions calls. This command does not require GitHub or `gh`. |
| `npm run format` | Format authored Haxe and Go in the native and disposable generated trees. |
| `npm run lint` | Check BeadsHX shell syntax and run the complete bootstrap policy check. CI adds locked ShellCheck analysis. |
| `npm run package` | Create the deterministic development bootstrap ZIP. It is not a release package. |
| `npm run clean` | Remove generated Go, BeadsHX binaries, and the development ZIP. |
| `npm run hooks:install` | Install the versioned repository hooks after it checks the pinned Beads client and developer tools. |

The package is written to
`build/packages/beadshx-development-bootstrap.zip`. It contains the
development binary, generated Go source, licenses, source locks, and toolchain
locks. Its fixed entry order and timestamps make repeated packages identical
when their inputs are identical. It does not identify itself as upstream
`bd`, and it is not release or compatibility evidence.

For the exact read-only command coverage and the separate server qualification
command, see [Read-only development preview](readonly-preview.md). A passing
bootstrap build alone does not qualify the read-only profile.

`npm run ci:local` stores one log and one lock report for each lane. It does
not require `gh`, GitHub credentials, or a hosted runner. A clean setup still
downloads the locked npm, compiler, and scanner inputs.

The supported local CI path uses Bash on Linux or macOS. Native Windows CI is
not part of the bootstrap contract.

Command inventory generation also requires Docker. It compiles the exact
Linux/AMD64 CGO and non-CGO probes in the digest-pinned Go container. It then
runs the probe binaries with networking disabled and with empty, monitored
HOME, XDG, temporary, and working directories. Dependency and build caches
live under the operating system user-cache directory, outside the repository;
they cannot enter package discovery or the committed inventory.

Equivalent `make beadshx-*` targets exist for contributors who use Make. Use
`make beadshx-ci-local` for the local CI path. The `npm` names are the canonical
documented surface.

## Domain contract tests through haxe.go

The domain contract tests `test/identifiers` and `test/issue_model` run in
the Haxe interpreter. No `bdhx` command uses most of the domain code yet, so
the product build does not compile that code to Go.
`scripts/beadshx/test-domain-native.sh` closes this gap:

1. It compiles both tests through the locked haxe.go in one Haxe run
   (`test/domain_native/compile.hxml`).
2. It builds each test with Go and runs the binary.
3. A test passes when its binary exits with status 0 and prints the same
   PASS line as its interpreter run.

The generated Go and the binaries go to the ignored `build/domain-native/`
directory, never to `generated/`. `npm run test:focused` runs the script.
The bootstrap check (`npm run bootstrap`, and the hosted bootstrap lane)
runs it too. You can also run the script alone. It takes about 30 seconds on
an idle machine.

If the interpreter run passes and the native run fails, the cause is
probably in the compiler. The locked haxe.go does not print the message of
an uncaught Haxe exception, so a failed native assertion shows only a Go
stack trace. Run the interpreter test to see which assertion failed.

## Upstream oracle build manifest

`npm run build:oracle` builds the oracle with upstream's `make build`. Then it
writes `build/bin/bd-upstream.manifest.json` next to the binary. The manifest
records these values:

| Field | Value |
| --- | --- |
| `sha256` | The SHA-256 checksum of the binary. |
| `identity` | The line that `bd-upstream version` prints. |
| `builtAt` | The build time, in UTC. |
| `source.commit` | The upstream commit that the build used. |
| `source.lock` | The path, commit, and version of the upstream lock file. |
| `build.go` | The Go version that compiled the binary. |
| `build.goos`, `build.goarch` | The target platform. |
| `build.cgoEnabled` | The `CGO_ENABLED` setting. |
| `build.buildTags`, `build.ldflags` | The build tags and linker flags that upstream's `make build` passed. |
| `reproducible`, `reason` | `false`: the oracle build is not byte-reproducible. `reason` tells why. See [Baseline artifact checksum](#baseline-artifact-checksum). |

The `build` values come from the build information in the binary
(`go version -m`). Thus they show the toolchain that actually built the oracle.
Upstream's Makefile sets `GOTOOLCHAIN` from the Go version in upstream's
`go.mod`. Thus this Go version can be different from the Go version that
builds `bdhx`.

Before the parity suite uses the oracle, it runs
`scripts/beadshx/oracle-manifest.sh check`. The check fails if the manifest is
missing, or if the manifest names a commit that is not the locked commit. It
also fails if the checksum of the binary is not the checksum in the manifest.
To correct a failure, run `npm run build:oracle`. `npm run test:parity` builds
the oracle first if the binary or its manifest is missing. If you copy the
oracle to a different location, copy its manifest with it. The manifest has the
name of the binary followed by `.manifest.json`. The hosted upstream-oracle lane
keeps the manifest next to the binary in its evidence artifact.

### Baseline artifact checksum

The oracle build is not byte-reproducible. Upstream's `make build` has no
`-trimpath`, so each binary contains the path of its build directory. BeadsHX
does not add `-trimpath`, because the oracle must be upstream's exact build.

The checksum in `upstream-build-baseline.json` and `.beads-toolchain`
identifies one artifact: the darwin/arm64 Go 1.26.5 build of 2026-08-14. That
artifact is the M00 baseline evidence and the Beads client that the `bd`
dispatcher verifies. It is not the expected checksum of a new build, and no
build is compared with it. The two files must record the same checksum.

These facts prove the identity of an oracle build: the locked source commit,
the version line, and the Go version, platform, CGO setting, tags and ldflags
read from the binary. The manifest records them with the build's own sha256,
and the parity harness refuses an oracle whose manifest is missing or does not
match.
