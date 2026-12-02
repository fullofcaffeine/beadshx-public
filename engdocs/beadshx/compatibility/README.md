# BeadsHX compatibility reference

These pages describe in detail what `bdhx` does today, and where it still
differs from upstream Beads. The compatibility target is upstream `bd`
v1.2.1. Upstream behavior is the authority: "like upstream" on these pages
means that the parity tests check that `bdhx` prints the same output as
upstream for that case.

For a short overview, see the [project README](../../../README.md).

## Pages

| Page | What it covers |
| --- | --- |
| [Read commands](read-commands.md) | The commands that `bdhx` runs, issue prefixes, flags, argument checks and the role warning |
| [Output](output.md) | When commands print JSON, the JSON records, agent mode and colors |
| [Configuration](configuration.md) | The `.beads/.env` file, the `config` commands, and the config, permission and port warnings |
| [Workspace discovery](workspace-discovery.md) | How `bdhx` finds the workspace: `-C`, `BEADS_DIR`, `BEADS_DB`, `--db`, the `db` setting, redirects, `metadata.json` and older layouts |
| [Storage modes](storage-modes.md) | Embedded, server, shared-server and proxied workspaces, database names, the schema version check, strict read-only mode, gate locks and the workspace identity check |
| [Snapshot extension](snapshot.md) | `bdhx snapshot`, a read-only command that upstream does not have |
| [Known limits](limits.md) | Every known difference from upstream, grouped by topic, with its tracking task |

## Compatibility manifest

[compatibility/manifests/beads-v1.2.1.json](../../../compatibility/manifests/beads-v1.2.1.json)
records the same facts in machine-readable form: one record for each
upstream command, with its implementation and verification state, and one
difference record for each item on [Known limits](limits.md). The
[generated report](../../../compatibility/generated/beads-v1.2.1.md) shows
the totals. `scripts/beadshx/check-compatibility-manifest.sh` fails when a
task ID on the limits page has no difference record, or when a difference
quotes text that the page no longer contains. So update the manifest in the
same change as the page. A candidate-only parity case checks a refusal or
another BeadsHX-only result, so it is linked to the difference that it
demonstrates and never counts as parity.

The same check compares the commands that the manifest marks partial or
implemented with the command registry that the parser uses
([Read commands](read-commands.md#commands)). When you port a command, add
its path to `src/beadshx/cli/CommandRegistry.hx` and change its
`implementationState` in the same change.

The manifest also records the read-only profile for each storage mode
(ADR 0011), and the generated report shows that table. The profile is green
only in a mode that the table marks green. A partial mode names the sections
of [Known limits](limits.md) that keep it partial, so rename such a section
in the same change as the manifest.

## Words used on these pages

- **Workspace:** a `.beads` directory with its configuration and its
  database.
- **Upstream** or **the oracle:** the pinned upstream `bd` v1.2.1 binary. The
  tests build it as `build/bin/bd-upstream`. A BeadsHX release build never
  calls it.
- **Embedded, server, shared-server and proxied:** the four ways to reach
  the database. [Storage modes](storage-modes.md) explains them.
- **Lookup, setup and redirect:**
  [Workspace discovery](workspace-discovery.md#words-used-on-this-page)
  explains them.
- **Not available yet:** the error that `bdhx` prints instead of running a
  case that it cannot match yet, for example one where upstream would write.
  The command exits with code 1 and changes nothing.

## How parity is checked

The parity suite runs each case twice, once with `bdhx` and once with the
oracle, in fresh disposable workspaces that the oracle creates. It compares
stdout, stderr and the exit code. For most cases it also checks that `bdhx`
changed no file in the workspace. Run it with `npm run test:parity` (or
`make beadshx-parity`). The cases are in
[scripts/beadshx/test-parity-smoke.sh](../../../scripts/beadshx/test-parity-smoke.sh).

Some cases also compare the logical database state. After both runs, the
suite exports the Dolt database of each side with
[scripts/beadshx/logical-state](../../../scripts/beadshx/logical-state/main.go):
every table row for row, the views, and the revision state (the commit graph,
the message and changed tables of each commit, the branches and the working
set). A byte check cannot compare two databases that both changed, because
Dolt writes different bytes for equal data. In a read case, each side must
keep the state from before the run exactly. A write case compares the two
sides with declared rules. These rules remove only what the moment of a run
decides, such as commit hashes, the times that the runs stamp, and random
lock values. The `generated-id` rule also gives the IDs that a create
without `--id` makes the same names on both sides; the parity cases do not
use it yet. `logical-state rules` gives the reason for each rule.
[scripts/beadshx/test-logical-state.sh](../../../scripts/beadshx/test-logical-state.sh)
tests that the comparison finds the differences that the output hides.

Some output differs between two correct runs. Before it compares the output,
the suite rewrites only these declared values, with
[scripts/beadshx/output-normalizers](../../../scripts/beadshx/output-normalizers/main.go):
the temporary paths of each side, the times and durations that a run prints,
the order of output that upstream builds from a Go map, and the name and
version that each build prints for itself. Each normalizer has a name, and
it declares the values that it rewrites, why they change from run to run,
and which comparisons can use it. `output-normalizers rules` prints these
declarations. A normalizer rewrites nothing else. For example, `work-path`
replaces only the exact path of that side's work directory, never a longer
path or the other side's path. Each comparison names its normalizers, and
each case writes them to the `normalizers` file of its evidence. The tests
of each normalizer show that it rewrites its declared value, that it keeps
values that only look like it, and that a difference outside the declared
value still fails the comparison.

Cases where `bdhx` refuses on purpose run as candidate-only cases: they check
the exact refusal of `bdhx`, and that it wrote nothing.

Server-mode and proxied workspaces need a running Dolt server, which the
parity suite does not start.
[Read-only development preview](../operations/readonly-preview.md) describes
the separate proxied-server qualification.

### The environment of each side

Each side of a case runs with `env -i`, so it gets no variable from your
environment except `PATH`. Your `BEADS_*`, `BD_*`, `GIT_*` and terminal
variables, such as `BEADS_ACTOR` or `TERM`, do not reach a side. The suite
gives each side only these values:

- `PATH`, from your environment.
- `TMPDIR`, an empty directory of that side in the case, such as
  `<case>/oracle-tmp`.
- `GIT_CONFIG_GLOBAL`, an empty file of the run, and `GIT_CONFIG_NOSYSTEM=1`.
  Git reads no Git config of your machine.
- `TZ=UTC`. Your `TZ` and the zone of your machine do not reach a side. See
  [Time and the clock](#time-and-the-clock).
- The variables that the case sets, such as `HOME`, `XDG_CONFIG_HOME` and
  `BEADS_ACTOR`. A case that needs an actor, a terminal type (`TERM`), a
  locale or another zone sets it. A `TZ` that the case sets replaces `UTC`.

Each side reads `/dev/null` as stdin. A terminal case gives the side a
pseudo-terminal instead. The suite also writes the database fixture, and
the records that a setup adds, with `env -i`, the same Git config and
`TZ=UTC`. The suite removes your `BEADS_*`, `BD_*`, `DOLT_*` and `GIT_*`
variables from its own environment, and its own commands use a `TMPDIR` in
the test root. Its helpers that open a Dolt database, `fixture-sql` and
`logical-state`, keep the Dolt global state in the test root too
(`DOLT_ROOT_PATH`), not in your `$HOME/.dolt`.
Thus a run writes its temporary files only in the test root.

At the end of each case, the suite makes sure that each side left its
`TMPDIR` empty. Some upstream state stays there on purpose, for example the
circuit breaker of a server case in `beads-circuit`. The case names that
state. Any other file fails the case. At the end of the run, the suite
looks for leaks. A leak is a process that the run started and that still
runs, such as a watch or a process that a side left behind. A file in the
`TMPDIR` of the suite, or a change to the Git config of the run, is a leak
too. The suite prints each leak on a `parity teardown:` line and stops each
process. A leak fails the run. A run without a leak prints
`parity teardown: no leaked process or file`.
[scripts/beadshx/test-parity-hygiene.sh](../../../scripts/beadshx/test-parity-hygiene.sh)
tests the environment, the zone, stdin, the Git config, the `TMPDIR` and the
leak report. It also tests the ages that the human stale views print in
whole days: when the candidate of a stale case starts, each issue that its
view lists must be a whole number of days and a half old, within an hour. See
[Time and the clock](#time-and-the-clock).

Two runs can run at the same time, also with the same `TMPDIR` and `HOME`.
Each run makes its own test root with `mktemp`. The fixtures, the helpers
that the run builds, the Git config of the run, and the `HOME`, Dolt global
state (`$HOME/.dolt`) and `TMPDIR` of each side are all in that root. The
hygiene test starts two runs at the same time, from one `TMPDIR`, one `HOME`
and one evidence directory. Each run takes a database case, a case whose
setup writes rows, and a watch case in which the oracle writes issues. Both
runs must pass and report no leak. Each side of each case must run in the
root of its run, with its `HOME`, `TMPDIR` and Git config there too. The
runs must leave nothing in the shared directories or under `build/`. The
runs write to only two shared places: the build cache and telemetry of the
go command, which builds the helpers, and the evidence directory. When two
runs of one checkout fail the same case at the same time, both copy their
bundle to the same directory, and the two copies can mix. To keep both, give
each run its own `BEADSHX_PARITY_EVIDENCE`.

### Time and the clock

BHX-M06-05 asks the runner to control the clock. The runner does not change
the clock of either binary. No clock tool is admitted, and `bdhx` gets no
clock variable that upstream lacks. The owner, fullofcaffeine, decided this
on 2026-12-01 (beadshx-m06-05).

The runner controls time in three ways:

1. It sets `TZ` on every case: `UTC`, unless the case declares another zone.
2. A case that depends on an age or a date sets the timestamps in its fixture
   data, far from each threshold. To test another time, change the data, not
   the clock.
3. Output that prints the wall time or the duration of the run itself passes
   through a declared normalizer in the tested registry, with its upstream
   source line.

A case that these three means cannot make stable is an owner question. This
record does not edit the PRD; it governs over the word "clock" in BHX-M06-05.

### Run only some cases

A full run takes more than an hour. To run only some cases, set
`BEADSHX_PARITY_CASE` to their scenario IDs. A scenario ID is the text after
`START` in the log of a run, for example `database/count-json` or
`store-failure/missing-embedded/info`. The compatibility manifest cites the
same IDs. Separate the IDs with commas, spaces or line feeds. An entry can
also be a shell pattern, such as `no-workspace/count_*`. Put quotes around a
pattern, so that your shell does not expand it.

```sh
BEADSHX_PARITY_CASE=database/count-json scripts/beadshx/test-parity-smoke.sh
BEADSHX_PARITY_CASE='no-workspace/where database/list-*' make beadshx-parity
```

The run always builds the database fixture that the database cases copy.
Then it runs only the selected cases, and the summary counts only these
cases. A run of a few cases takes about one minute. If an entry names an
unknown family, the run stops before it builds anything. If an entry selects
no case, the run fails at the end and names that entry.

### Failure evidence bundles

When a case fails, the suite writes an evidence bundle for that case. The
bundle is in `bundle/<scenario ID>/` in the test root that the failed run
keeps. The suite also copies it to
`build/evidence/parity/bundle/<scenario ID>/`, which CI uploads with the
other parity evidence. To copy it to another directory, set
`BEADSHX_PARITY_EVIDENCE`. A bundle holds these files:

- `case.json`: the scenario ID, the comparison, the harness variables and
  setup functions that shaped the case, and its normalizers. For each side,
  it gives the directory, the complete environment of the side, the program
  and the arguments. It also gives the name, identity and SHA-256 digest of
  both binaries, the commit, the suite line of the case, and the digest of
  each file in the bundle. It lists the variables that each side gets from
  your environment: only `PATH`.
- `outputs/`: each file of the case, such as the raw and normalized stdout
  and stderr of both sides and the logical state reports.
- `diff/`: a unified diff of each output that is different on the two sides.
- `locks.json` and `upstream-locks/`: the source and toolchain locks.
- `setup.sh`: the setup functions of the case, if it has some.
- `replay.sh`: runs this case again.

To replay a case, check out the commit that `case.json` gives, build the two
binaries, and run `replay.sh [ORACLE] [CANDIDATE]` from the bundle. Without
arguments, it uses the binaries in `build/bin`. If it runs outside the
checkout, set `BEADSHX_REPOSITORY` to the checkout. The replay runs the suite
with `BEADSHX_PARITY_CASE` set to this case only. It exits with the status of
that run: 0 if the case passes now, and the failure status if the mismatch
occurs again. It writes a note if a binary or the commit is not the one that
the bundle gives.

A bundle must not contain machine-local data. Before the suite copies a
bundle, it replaces these values with placeholders: the test root
(`<test-root>`), the HOME of each side (`<oracle-home>` and
`<candidate-home>`), the paths of the two binaries (`<oracle>` and
`<candidate>`), the repository (`<repository>`), your HOME (`<home>`), your
TMPDIR (`<tmp>`), your PATH (`<path>`) and the host name (`<host>`). Then it
runs the privacy check,
`scripts/beadshx/check-local-paths-staged.sh --tree`, on the bundle. If the
check finds a machine-local path or private content, the suite does not copy
the bundle and prints the findings without their values.

A failure outside a case, for example in the database fixture, writes no
bundle. An interrupted run (exit 130 or 143) writes no bundle either.
[scripts/beadshx/test-parity-bundle.sh](../../../scripts/beadshx/test-parity-bundle.sh)
tests the selector, the bundles and the replay.
