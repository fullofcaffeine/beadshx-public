# Read-only development preview

BeadsHX is a development candidate. Keep the pinned upstream `bd` as the
primary task client. This preview does not qualify production database use,
write commands, every Beads flag, or the complete M08 read-only milestone.

## Command coverage

This table lists the commands that also have proxied-server differential
coverage. For every command that `bdhx` runs, and its known limits, see the
[compatibility reference](../compatibility/README.md). A handler does not
prove compatibility for every argument or backend.

| Commands | Embedded differential coverage | Proxied-server differential coverage |
| --- | --- | --- |
| `list`, `show` | Text, JSON, filters, relationships, and watch cases in the parity corpus | `list --json --all`; `show --json ID` |
| `count` | Count and grouped-count cases | `count --json`; `count --by-status --json` |
| `ready` | Filters, blocked state, molecules, and gate cases | `ready --json --limit 0` |
| `search`, `query` | Search and query cases | `search --json Proxied`; `query status=open --json` |
| `stale`, `orphans` | Stale and orphan cases | `stale --json --days 1`; `orphans --json` |
| `children`, `dep list` | Relationship cases | `children ID --json`; `dep list ID --json` with a nonempty parent relation |
| `where`, `info`, `ping`, `status` | Workspace, diagnostics, and database cases | `where --json`; the other three commands explicitly reject this backend |
| Root help, `version` | Development identity, parsing, and terminal cases | No database backend required |

The scripts define the exact cases and normalizations. In particular, the
embedded suite normalizes workspace paths and ping durations. Watch checks
separate task state from documented transient embedded-engine files. Development
identity deliberately differs from upstream. Do not interpret those differences
as full byte-for-byte compatibility.

The other commands, such as the configuration, comments, history, other
dependency and graph commands and `snapshot`, have embedded coverage only.
Several of them report that they are not available yet in a server-mode or
proxied workspace; see [Known limits](../compatibility/limits.md). Native Go
storage bridges remain in the current implementation; this preview is not
completion evidence for the Haxe-only port.

## Reproduce qualification

Use the locked toolchain and a Docker host that can run the pinned Dolt server
image. From the repository root, run:

```sh
npm run bootstrap
npm run build:oracle
npm run test:parity
scripts/beadshx/test-proxied-readonly-contract.sh
scripts/beadshx/test-proxied-readonly.sh
```

The server tracer pulls `dolthub/dolt-sql-server:2.2.0` when it is missing.
It stops before the tests when the local image has no digest that
`testFixtures.doltSqlServer` in `engdocs/beadshx/program/toolchain-locks.json`
locks. Remove such an image and run the tracer again; a changed digest is an
owner question (ADR 0011).

Rebuild both binaries before qualification. A binary left in `build/bin` from
an earlier checkout is not evidence for the current source. Record the source
commit, toolchain lock, binary hashes, host, and command logs with each run.

The embedded suite initializes marked temporary workspaces with the upstream
binary. It compares exit codes, stdout, and stderr and checks candidate file
state before and after each read. The server tracer uses a temporary workspace
and an isolated test server. It compares decoded JSON, requires empty stderr
and successful exit, and checks the native revision, complete working database hash, working set, proxy identity,
configuration, filenames, file contents, and modes around candidate reads.
The sole content exception is the upstream proxy connection log: reads and
the SQL observer append trace records, so the test requires its existing
contents to remain an unchanged prefix. This is logical read-only behavior,
not a claim of zero filesystem writes. The test separately checks the exact
refusal from `info`, `ping`, and `status` on the proxied-server backend.
A skipped server test fails qualification.

A passing run qualifies only the cases in that run on its recorded host and
backend. Extend the corpus and rerun both backends before extending the claim.
For real-workspace use, first follow the staged gates in
[data-safety.md](data-safety.md). No automated qualification command may target
a primary task database.
