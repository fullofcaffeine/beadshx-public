# Toolchain locks

BeadsHX admits one Linux bootstrap profile before it adds platform-specific
release profiles. The machine-readable authority is
`engdocs/beadshx/program/toolchain-locks.json`.

Run `npm run setup:haxe` on a clean checkout. Then run
`npm run verify:toolchains`. This command checks the exact shared Node, npm,
Haxe, Haxe Formatter, Lix, Go, GolangCI-Lint, pre-commit, Gitleaks, haxe.go,
and Dolt module inputs.

The `testFixtures.doltSqlServer` entry locks upstream's Dolt server test image,
`dolthub/dolt-sql-server:2.2.0`, by its index and platform digests (ADR 0011),
and the proxied lane refuses a local image whose digest is not locked.

The setup command always runs `npm ci`. The haxe.go checkout must be clean and
must not depend on another Git object store. Go commands use `GOWORK=off` and
reject module replacements. The repository checks the installed Gitleaks
binary against its platform hash.

See `build-commands.md` for the complete BeadsHX build, test, package, and
recovery command surface.

Each hosted job checks the `linux-ci` runner profile before its lane starts.
The bootstrap job also checks every executable that generates or builds the
bootstrap. A runner-image change fails the job until a contributor reviews the
new image manifest and updates the lock.

The Linux values come from GitHub's Ubuntu 24.04 runner manifest. The lock
records the reviewed image version and review date because the manifest moves
when GitHub publishes a new image. GitHub rolls a new image out gradually, so
a job can still land on an older admitted image. A tool whose version differs
between admitted images is locked on each image entry instead. Git is such a
tool: images 20261111.370.1, 20261116.376.1, 20261122.23.1 and 20261129.29.1
ship Git 2.56.1, while the two earlier images ship 2.56.0. GitHub also
assigns unpublished builds, such as 20261116.133.1, that have no published
manifest; they stay unadmitted (beadshx-s0x4).

The agent may admit a GitHub `ubuntu-24.04` runner image without an owner
question when all of these are true. (1) `actions/runner-images` has a release
tag `ubuntu24/<date>.<n>` for the image. (2) `images/ubuntu/Ubuntu2404-Readme.md`
at that tag's commit states exactly the image version. (3) Every tool that
`linuxCi` locks has its locked version in that manifest, and the image entry
records the Git version. (4) The entry cites the manifest by its 40-character
commit. (5) The admission is its own commit and changes only the image entry,
its test and its doc line. An unpublished build, a changed locked tool version,
or a new runner label or operating system stays an owner question. The owner,
fullofcaffeine, approved this rule on 2026-11-30 (beadshx-lard).

The Linux profile does not admit macOS, Windows, or another architecture.
Each later release profile must add its own compiler, linker, native library,
and packaging-tool locks before it can publish artifacts.

The current build uses Go 1.26.11, released on 2026-11-10 with security fixes
listed in the [Go release history](https://go.dev/doc/devel/release#go1.26.11).
This patch update supersedes Go 1.26.10 and the initial Go 1.26.5 build pin in
the port PRD. The Beads v1.2.1 compatibility target and database format remain
unchanged. The source archive checksum in the shared lock also pins Nix builds
and development shells through `overlay.nix`.

Historical command and native-boundary inventories still use the original
Go version from `upstream/locks/beads-v1.2.1.json`. Their policies and evidence
record that original compiler. They must not inherit the current build pin,
or claim that old measurements came from a newer compiler.
