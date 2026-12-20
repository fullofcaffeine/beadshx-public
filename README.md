# BeadsHX

BeadsHX is an experimental port of [Beads](https://github.com/gastownhall/beads),
the dependency-aware issue tracker, to Haxe. The Haxe source compiles to Go
with the haxe.go compiler. The compatibility target is Beads v1.2.1.

Why: the goal is a Beads whose application behavior is written in Haxe, with
precise types, under `src/beadshx/`. Go keeps what it already does well: the
Dolt database, its driver and the platform tooling. The BeadsHX binary,
`bdhx`, uses the same workspaces and the same database as upstream `bd`, so
both can read the same issues.

[![BeadsHX CI](https://github.com/fullofcaffeine/beadshx/actions/workflows/beadshx-bootstrap.yml/badge.svg)](https://github.com/fullofcaffeine/beadshx/actions/workflows/beadshx-bootstrap.yml)
[![License](https://img.shields.io/github/license/fullofcaffeine/beadshx)](LICENSE)

## Status

BeadsHX is not a stable replacement for `bd`. The port is incomplete, and no
BeadsHX release is available. Use upstream Beads for real work.

- **Works today:** a read-only profile. `bdhx` runs the Beads commands that
  list, show, search and graph issues, and the ones that read the
  configuration. For each tested case, it prints the same output as upstream
  `bd` v1.2.1.
- **Experimental writes** change the embedded database. For example,
  `bdhx ready` lists available issues. `bdhx ready --claim` takes the first
  available issue and records the assignment in its history.
- The upstream `bd` binary is only a test oracle: a reference that the tests
  compare `bdhx` with. A BeadsHX release build never hands a command to it.

## See it run

`bdhx list --all`: every issue at a glance, with epics as trees, colored
priorities and status icons.

![bdhx list --all](engdocs/beadshx/images/bdhx-list.svg)

`bdhx ready`: the work you can start now — issues with no open blockers.

![bdhx ready](engdocs/beadshx/images/bdhx-ready.svg)

`bdhx show`: one issue's details, description, acceptance criteria and
relations.

![bdhx show](engdocs/beadshx/images/bdhx-show.svg)

`bdhx graph`: an epic's dependency graph, drawn in layers.

![bdhx graph](engdocs/beadshx/images/bdhx-graph.svg)

`python3 scripts/beadshx/render_screenshots.py` generates these images from a
demo workspace ([how](engdocs/beadshx/images/README.md)).

## Build and run

From the repository root, install the locked Haxe toolchain, generate the Go
source and build the binary:

```sh
npm run setup:haxe
npm run generate
npm run build
```

The binary is `build/bin/bdhx`. Try it in a disposable workspace.
Use `bdhx --readonly ready` to list issues without claiming one.
For a test that races two workers and checks the winner with upstream
`bd`, see the [claim and release test](scripts/beadshx/test-claim-unclaim.sh).
See also
[data safety](engdocs/beadshx/operations/data-safety.md) and
[all build commands](engdocs/beadshx/operations/build-commands.md).

## Commands

- **Workspace and status:** `version`, `where`, `info`, `ping`, `status`
- **Issues:** `list`, `show`, `children`, `search`, `query`, `count`,
  `ready`, `stale`, `orphans`, `comments`, `label list`, `label list-all`,
  `history`
- **Embedded claims** use `update ID --claim` for a specific issue,
  `ready --claim` for the next one, and `unclaim ID` to release it.
- **Dependencies and graphs:** `dep list`, `dep tree`, `dep cycles`,
  `blocked`, `graph`, `graph check`
- **Reference lists:** `types`, `statuses`
- **Events journal:** `events`, `events tail`, `events export`
- **Configuration:** `config get`, `config list`, `config show`,
  `config validate`, `config drift`
- **BeadsHX extension:** `snapshot`, a read-only snapshot of every issue

[Read commands](engdocs/beadshx/compatibility/read-commands.md) describes
each command in detail.

## Main limits

- `update` only supports claims. Claim and release operations require
  an embedded workspace.
- On a database with an older schema and no Dolt remote, `bdhx` stops with
  upstream's read-only error. Upstream would migrate the database.
- In a server-mode or proxied workspace (the database runs in a Dolt
  server), some commands, such as `dep tree`, `blocked`, `graph`, `history`
  and the `config` commands, report that they are not available yet.
- In shared-server mode, every command that reads the database reports that
  it is not available yet.
- A workspace that has only a legacy `.beads/config.json` is refused,
  because upstream would rewrite that file.

[Known limits](engdocs/beadshx/compatibility/limits.md) lists every known
difference from upstream.

## What Haxe changes

BeadsHX matches upstream output byte for byte for the commands it ports, and
writes them in typed Haxe. The port is also an experiment in what that
changes. These are the results so far. Each claim links to code that you can
check, and [What Haxe changes: the evidence](engdocs/beadshx/why-haxe.md)
gives the details, the counts and the costs.

- **Failures are typed data, and the compiler checks every case.** A lookup
  ends in one of a closed set of outcomes, and a `switch` without a default
  case must handle each one:

  ```haxe
  // src/beadshx/domain/PartialIssueId.hx
  return switch resolution {
  	case ResolvedIssueId(_): null;
  	case UnmatchedIssueId: IssueNotFound(input.toString());
  	case AmbiguousIssueId(matches): IssueIdAmbiguous(input.toString(), matches.map(match -> match.toString()));
  };
  ```

  Upstream checks for the sentinel error first, then falls back to searching
  the message text (`strings.Contains(err.Error(), "no issue found matching")`).
  Upstream's product code searches error text like this in 32 places. In
  BeadsHX, one function writes each message. When the "no issue found"
  messages moved to it, 11 hand-copied strings went away, and 13 new parity
  cases found and fixed a quoting difference from upstream. Every
  [diagnostic code](src/beadshx/diagnostic/DiagnosticCode.hx) needs an ID,
  an exit status and an output route before the program compiles. About a
  third of the failure sites still carry a bare message; they move to typed
  codes as the port continues.
- **Side effects stay at the edges.** Every line that `bdhx` prints goes
  through one output port. The query engine turns a query into a plan that
  tests can inspect, and it does its time work through a one-method
  interface, so its tests run with a fake, without a Go build or a database.
  This is a design choice that any language allows; Haxe enums and switches
  make it cheap.
- **Every ported behavior is checked against upstream.** About 4,000 parity
  cases run `bdhx` and the real `bd` binary and compare stdout, stderr and
  the exit code. Most cases also check that `bdhx` changed no file, and some
  compare the database state. A typed error plan, a hash of every generated
  Go file, and a limit on handwritten Go that may only go down guard the
  rest.
- **Duplicate rules become visible.** Writing each rule once, as a type with
  a parser, showed where upstream has two: two parsers for child issue IDs
  that disagree on `bd-abc.`, two tables of issue-type aliases with different
  entries, and two database-name checks. BeadsHX keeps both versions where
  upstream uses both, explicit and tested.
- **Mixed-up arguments stop compiling.** Upstream passes issue IDs, prefixes
  and database names as plain strings, so swapping two arguments still
  compiles. In BeadsHX they are distinct types, such as
  [`IssueId`](src/beadshx/domain/IssueId.hx) and
  [`IssuePrefix`](src/beadshx/domain/IssuePrefix.hx). Code can make one only
  through a parser, or from a value that the database returned, and at run
  time it is a plain string. These types are defined and tested against
  upstream's own test tables; the commands start to use them next.

### Why this suits AI-assisted engineering

Typed compile errors and the parity oracle let an agent find and fix its own
mistakes before a person reviews the work. AI agents wrote about nine in ten
commits since v1.2.1, under the owner's direction and review. A type error
names the line and the mismatch. An exhaustive switch lists every place a new
case must reach. Upstream file-and-line references in the documentation let a
reviewer, human or agent, check each rule. The parity suite decides what
upstream would print, so no one has to guess. The other checks stop real
mistakes too: for example, the Windows build of the generated Go refused a
draft that used a Unix-only file handle.

The port also improves the compiler. BeadsHX is the main real-world test of
the haxe.go compiler ([reflaxe.go](https://github.com/fullofcaffeine/reflaxe.go)):
it found more than 15 compiler defects that are now fixed in the compiler,
most with a regression test. It also drives compile speed: one round of that
work cut the Haxe compile step of BeadsHX by a third.

### What it costs

- `bdhx` is read-only for now, so this compares a partial port with a full
  issue tracker.
- The typed domain is new, and most commands do not use it yet. About 40
  untyped values remain at the SQL boundary, and the rule against untyped
  code is enforced by review until its CI check lands. Haxe null safety is
  not enabled.
- The code is not always smaller. Some ported features are shorter than
  upstream (`count`, `query`, `dep tree`), and `ready` is longer. The command
  layer is one large file that still needs splitting.
- The generated Go is about four times the size of the Haxe source and is not
  meant for people to read. A Go stack trace points at generated code.
- The compiler is young. BeadsHX still finds defects in it, and each update
  of the compiler lock touches about 15 files.
- About 2,700 lines of handwritten Go remain, for server-mode reads. They may
  only shrink. Runtime speed and binary size are not compared with upstream
  yet.

## Documentation

- [Compatibility reference](engdocs/beadshx/compatibility/README.md): how
  `bdhx` matches upstream, topic by topic, and how parity is tested.
- [Compatibility report](compatibility/generated/beads-v1.2.1.md): every
  upstream command with its implementation and verification state, generated
  from the [compatibility manifest](compatibility/manifests/beads-v1.2.1.json).
- [Read-only development preview](engdocs/beadshx/operations/readonly-preview.md):
  what the read-only profile qualifies, and how to reproduce it.
- [What Haxe changes: the evidence](engdocs/beadshx/why-haxe.md): what the
  typed Haxe port changes in the code, how it is checked, and what it costs.
- [Port specification](beadshx-complete-port-prd.md) and
  [source index](engdocs/beadshx/program/source-index.md): the scope of the
  port and its evidence.

## For contributors

- Run the parity suite with `npm run test:parity` (or `make beadshx-parity`).
  It compares `bdhx` with the upstream oracle; the cases are in
  [scripts/beadshx/test-parity-smoke.sh](scripts/beadshx/test-parity-smoke.sh).
- `scripts/beadshx/check-compatibility-manifest.sh` checks the compatibility
  manifest. When you change a known limit or an M02 inventory, update the
  manifest in the same commit. When you add, rename or remove a parity case,
  run the script with `--write-attribution` and commit the manifest and the
  report. A new candidate-only case also needs a link from the difference
  that it demonstrates.
- The domain contract tests (`test/identifiers`, `test/issue_model`) run in
  the Haxe interpreter. No command uses most of the domain code yet, so
  [scripts/beadshx/test-domain-native.sh](scripts/beadshx/test-domain-native.sh)
  also compiles them through haxe.go and runs the native binaries.
  `npm run test:focused` and the bootstrap check run it. A failure only in
  the native run points at the compiler; see
  [build commands](engdocs/beadshx/operations/build-commands.md#domain-contract-tests-through-haxego).
- The handwritten Go islands under `internal/beadshx/` may only shrink.
  `make beadshx-test-native-pressure` fails when their non-test lines or
  imports grow above
  [compatibility/native-islands/baseline.json](compatibility/native-islands/baseline.json),
  or when an island calls `configfile.Load` or opens a writable store. After
  a deletion, it fails until `go run ./scripts/beadshx/island-guard --update`
  lowers the baseline in the same commit. The baseline also lists each island
  Go file, test or not: a file that is not in the list fails the gate, and
  `--update` only removes files from the list.
- The same gate checks the Go dependency graph of `bdhx`
  ([ADR 0010](engdocs/beadshx/decisions/0010-zero-handwritten-go.md)). Each
  package must be generated Go, the hxrt runtime, the Go standard library or
  an independent third-party module. Only the islands and the Haxe externs in
  [compatibility/native-islands/dependency-graph.json](compatibility/native-islands/dependency-graph.json)
  may reach upstream Beads packages. That reach and the count of externs over
  upstream packages may only shrink; the same `--update` lowers them. The
  check reads the generated Go, so run `make beadshx-generate` first.

## Upstream Beads overview

The text below describes the upstream Beads product. BeadsHX keeps this
documentation because upstream behavior is the compatibility authority.

# bd - Beads

**Distributed graph issue tracker for AI agents, powered by [Dolt](https://github.com/dolthub/dolt).**

**Platforms:** macOS, Linux, Windows, FreeBSD

[![Go Report Card](https://goreportcard.com/badge/github.com/steveyegge/beads)](https://goreportcard.com/report/github.com/steveyegge/beads)
[![Upstream release](https://img.shields.io/github/v/release/gastownhall/beads)](https://github.com/gastownhall/beads/releases)
[![npm version](https://img.shields.io/npm/v/@beads/bd)](https://www.npmjs.com/package/@beads/bd)
[![PyPI](https://img.shields.io/pypi/v/beads-mcp)](https://pypi.org/project/beads-mcp/)

**Docs:** https://beads.gascity.com/

Beads provides a persistent, structured memory for coding agents. It replaces messy markdown plans with a dependency-aware graph, allowing agents to handle long-horizon tasks without losing context.

```mermaid
flowchart LR
    create["bd create<br/>new bead"] --> depgraph["dependency<br/>graph"]
    depgraph --> ready["bd ready<br/>claimable work"]
    ready --> claim["bd update --claim<br/>agent takes it"]
    claim --> close["bd close<br/>work done"]
    close -->|blockers released| ready
    depgraph <-->|"bd dolt push / pull"| remote[("other machines<br/>and agents")]
```

## ⚡ Upstream Beads Quick Start

```bash
# Install beads CLI (system-wide - don't clone this repo into your project)
curl -fsSL https://raw.githubusercontent.com/gastownhall/beads/main/scripts/install.sh | bash

# Initialize in YOUR project
cd your-project
bd init

# Optional: refresh or install richer instructions for your agent
bd setup codex    # Codex CLI - installs skill, AGENTS.md guidance, and hooks
bd setup claude   # Claude Code - installs hooks/settings
bd setup factory  # Factory.ai Droid - creates/updates AGENTS.md
```

**Note:** Beads is a CLI tool you install once and use everywhere. You don't need to clone this repository into your project.

`bd init` creates or updates `AGENTS.md` by default so agents can discover the beads workflow, and also installs project Claude/Codex integrations unless you pass `--skip-agents` or `--stealth`. Use `bd setup --list` to see supported integrations, including `bd setup codex`, `bd setup factory`, `bd setup claude`, `bd setup mux`, `bd setup cursor`, and more. See [Agent and IDE setup](docs/getting-started/ide-setup.md).

Manual copy-paste is only for unsupported agents, existing projects where you cannot rerun `bd init`/`bd setup`, or custom instruction files. In those cases, run `bd onboard` and paste the printed snippet into the file your agent reads.

If your agent is not covered by `bd setup`, add this minimal `AGENTS.md` section:

```markdown
This project uses bd (beads) for issue tracking.

- Run `bd prime` for workflow context and command guidance.
- Use `bd ready`, `bd show <id>`, `bd update <id> --claim`, and `bd close <id>`.
- Use `bd remember "insight"` for persistent project memory; do not create MEMORY.md files.
- Do not use markdown TODO lists for task tracking.
```

## 🛠 Features

* **[Dolt](https://github.com/dolthub/dolt)-Powered:** Version-controlled SQL database with cell-level merge, native branching, and built-in sync via Dolt remotes.
* **Agent-Optimized:** JSON output, dependency tracking, and auto-ready task detection.
* **Zero Conflict:** Hash-based IDs (`bd-a1b2`) prevent merge collisions in multi-agent/multi-branch workflows.
* **Compaction:** Semantic "memory decay" summarizes old closed tasks to save context window.
* **Messaging:** Message issue type with threading (`--thread`), ephemeral lifecycle, and mail delegation.
* **Graph Links:** `relates-to`, `duplicates`, `supersedes`, and `replies-to` for knowledge graphs.

## 📖 Essential Commands

| Command | Action |
| --- | --- |
| `bd ready` | List tasks with no open blockers. |
| `bd create "Title" -p 0` | Create a P0 task. |
| `bd update <id> --claim` | Atomically claim a task (sets assignee + in_progress). |
| `bd dep add <child> <parent>` | Link tasks (blocks, related, parent-child). |
| `bd show <id>` | View task details and audit trail. |
| `bd prime` | Print agent workflow context and persistent memories. |
| `bd remember "insight"` | Store project memory that `bd prime` injects later. |

## 🔗 Hierarchy & Workflow

Beads supports hierarchical IDs for epics:

* `bd-a3f8` (Epic)
* `bd-a3f8.1` (Task)
* `bd-a3f8.1.1` (Sub-task)

**Stealth Mode:** Run `bd init --stealth` to use Beads locally without committing files to the main repo. Perfect for personal use on shared projects. See [Git-Free Usage](#-git-free-usage) below.

**Contributor vs Maintainer:** When working on open-source projects:

* **Contributors** (forked repos): Run `bd init --contributor` to route planning issues to a separate repo (e.g., `~/.beads-planning`). Keeps experimental work out of PRs.
* **Maintainers** (write access): Beads auto-detects maintainer role via SSH URLs or HTTPS with credentials. Only need `git config beads.role maintainer` if using GitHub HTTPS without credentials but you have write access.

## 📦 Installation

```bash
brew install beads           # macOS / Linux (recommended)
npm install -g @beads/bd     # Node.js users
```

**Other methods:** [install script](docs/getting-started/installation.md#quick-install-script-all-platforms) | [go install](docs/getting-started/installation.md#a-note-on-go-install-capability) | [from source](docs/getting-started/installation.md#build-dependencies-contributors-only) | [Windows](docs/getting-started/installation.md#windows-11) | [Arch AUR](docs/getting-started/installation.md#linux)

**Requirements:** macOS, Linux, Windows, or FreeBSD. See [docs/getting-started/installation.md](docs/getting-started/installation.md) for complete installation guide.

**Upgrading?** Replacing the binary is not always the whole story. Short
version: sync remote-backed databases with your current `bd`, back up with
`bd export --all`, upgrade the binary, then run `bd info --whats-new`,
`bd hooks install`, and `bd version`. If the upgrade crosses a schema
migration on a remote-backed database, exactly one designated clone runs
`bd migrate` and `bd dolt push`; other clones install the new binary
and run `bd bootstrap`. See the full
[upgrade guide](https://beads.gascity.com/getting-started/upgrading)
or [docs/getting-started/installation.md](docs/getting-started/installation.md#updating-bd).

### Security And Verification

Before trusting any downloaded binary, verify its checksum against the release `checksums.txt`.

The install scripts verify release checksums before install. For manual installs, do this verification yourself before first run.

On macOS, `scripts/install.sh` preserves the downloaded signature by default. Local ad-hoc re-signing is explicit opt-in via `BEADS_INSTALL_RESIGN_MACOS=1`.

See [docs/reference/antivirus.md](docs/reference/antivirus.md) for Windows AV false-positive guidance and verification workflow.

## 💾 Storage Modes

Beads uses [Dolt](https://github.com/dolthub/dolt) as its database. Two modes:

- **Embedded (default)** — `bd init`. Dolt runs in-process, data lives in
  `.beads/embeddeddolt/`, single writer. Recommended for most users.
- **Server** — `bd init --server`. Connects to an external `dolt sql-server`
  for multiple concurrent writers; data lives in `.beads/dolt/`.

Cross-machine sync uses `bd dolt push` / `bd dolt pull` against
`refs/dolt/data` on your git remote; `.beads/issues.jsonl` is an export for
viewers and interchange, not the source of truth or a backup. Back up and
migrate between modes with `bd backup`; reclaim space with `bd prune` /
`bd purge`.

Full detail — connection flags, sockets, maintenance, backup, and migration —
in the [Dolt backend guide](docs/architecture/dolt.md).

### Schema Version Guard

`bd` checks the database schema version at open time. If the database has been
migrated by a newer binary and an older binary tries to open it, `bd` exits
with an actionable error rather than issuing queries that fail with cryptic SQL
errors:

````
schema version mismatch: database is at v45, binary knows up to v42 (3 migrations ahead)

  Your bd binary is stale. Queries for dropped or renamed columns will fail
  with cryptic SQL errors (e.g. "column X could not be found in any table in scope").

  Rebuild from main:
    CGO_ENABLED=0 go build -tags gms_pure_go ./cmd/bd

  Or install the latest release:
    CGO_ENABLED=0 go install -tags gms_pure_go github.com/steveyegge/beads/cmd/bd@latest

  To proceed despite the risk (some read commands may still work):
    BD_IGNORE_SCHEMA_SKEW=1 bd <command>
    bd --ignore-schema-skew <command>
````

**When this fires:** only when the database schema is *ahead* of the binary
(a newer binary migrated the database; this binary doesn't know those
migrations). Normal upgrades, where the binary migrates the database forward,
are unaffected.

**Escape hatch:** `BD_IGNORE_SCHEMA_SKEW=1` (or `--ignore-schema-skew`) bypasses
the guard with a warning on stderr. Use this only if you know the forward
migrations are additive and safe for your specific workload.

## 🌐 Community Tools

See [docs/community-tools.md](docs/community-tools.md) for a curated list of community-built UIs, extensions, and integrations—including terminal interfaces, web UIs, editor extensions, and native apps.

See [docs/related-projects.md](docs/related-projects.md) for adjacent or complementary projects that solve different problems in the same neighborhood.

## 🚀 Git-Free Usage

Beads works without git. The Dolt database is the storage backend — git
integration (hooks, repo discovery, identity) is optional.

```bash
# Initialize without git
export BEADS_DIR=/path/to/your/project/.beads
bd init --quiet --stealth

# All core commands work with zero git calls
bd create "Fix auth bug" -p 1 -t bug
bd ready --json
bd update bd-a1b2 --claim
bd prime
bd close bd-a1b2 "Fixed"
```

`BEADS_DIR` tells bd where to put the `.beads/` database directory,
bypassing git repo discovery. `--stealth` sets `no-git-ops: true` in
config, disabling all git hook installation and git operations.

This is useful for:
- **Non-git VCS** (Sapling, Jujutsu, Piper) — no `.git/` directory needed
- **Monorepos** — point `BEADS_DIR` at a specific subdirectory
- **CI/CD** — isolated task tracking without repo-level side effects
- **Evaluation/testing** — ephemeral databases in `/tmp`

## 📝 Documentation

* [Documentation site](https://beads.gascity.com/) | [Installing](docs/getting-started/installation.md) | [Sync Concepts](docs/core-concepts/sync-concepts.md) | [Agent Workflow](AGENT_INSTRUCTIONS.md) | [Copilot CLI Setup](docs/integrations/copilot-cli.md) | [Copilot VS Code MCP](docs/integrations/github-copilot.md) | [Articles](ARTICLES.md) | [Sync Branch Mode](docs/reference/protected-branches.md) | [Troubleshooting](docs/reference/troubleshooting.md) | [FAQ](docs/reference/faq.md)
* [![Ask DeepWiki](https://deepwiki.com/badge.svg)](https://deepwiki.com/gastownhall/beads)
