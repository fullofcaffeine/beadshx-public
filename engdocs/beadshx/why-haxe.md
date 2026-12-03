# What Haxe changes: the evidence

BeadsHX ports Beads v1.2.1 from Go to Haxe, and the haxe.go compiler
([reflaxe.go](https://github.com/fullofcaffeine/reflaxe.go)) turns the Haxe
back into Go. This page collects what the port shows so far about that
choice: what typed Haxe changes in the code, how the project checks it, why
it suits work done by AI agents, and what it costs.

Every claim names a file, a line or a commit, so you can check it. Paths that
start with `cmd/bd/` or `internal/` are upstream Go in this repository, at the
v1.2.1 pin. Paths that start with `src/beadshx/` are BeadsHX Haxe. The counts
were taken on 2026-12-02 and change as the port grows.

Some of what follows is architecture that any language allows: the output
port, the time port, plans as data and the parity suite. Haxe makes these
cheap with enums, exhaustive switches and abstracts, but it does not make them
possible on its own. Section 4 separates the checks that need typed Haxe from
the ones that do not.

## 1. Types turn some mistakes into compile errors

### Identifiers are distinct types

Upstream passes identifiers as plain strings:

```go
// internal/validation/bead.go:139
func ValidateIDPrefixAllowed(id, dbPrefix, allowedPrefixes string, force bool) error
```

Swap `id` and `dbPrefix`, and the program still compiles. BeadsHX gives each
kind of identifier its own type:

```haxe
// src/beadshx/domain/IssuePrefix.hx:80
function checkIssueIdPrefix(id:IssueId, databasePrefix:Null<IssuePrefix>,
		allowedPrefixes:String, force:Bool):Null<IdentifierFailure>
```

`IssueId` (`src/beadshx/domain/IssueId.hx:38-60`) is a Haxe abstract over the
exact string, with a private constructor. Code can make one in two ways:
`parse`, which applies upstream's rule, and `ofStored`, which accepts a value
that the database already holds without a check, because the store is the
authority for its own rows. Passing a prefix or a raw string where an
`IssueId` belongs is a compile error. At run time the abstract is a plain
string.

These identifier types and the issue model are defined and tested against
upstream's own Go test tables (`test/identifiers`, `test/issue_model`). Most
commands do not use them yet: so far `list` and `ready` share the issue-type
alias table of the issue model. The typed application and storage ports
(BHX-M07-08 in the [port specification](../../beadshx-complete-port-prd.md))
adopt them next. Until then, the focused tests also compile these two tests
through haxe.go and run them as native programs, so a compiler defect in the
domain code shows before the ports use it.

Go can do part of this: a struct with an unexported field is opaque, sealed
interfaces model closed sets, and a linter can check that switches are
exhaustive. Upstream uses none of these here. It declares named types such as
`type Status string` (`internal/types/types.go:505`), but any string converts
into one: non-test upstream code has about 50 `types.Status(...)` and 66
`types.IssueType(...)` conversions, and the status check is repeated at each
entry point (`cmd/bd/create.go:172`, `cmd/bd/update.go:151` and `:946`,
`cmd/bd/graph_apply.go:657`). In Haxe, the opaque type, the closed enum and
the exhaustive switch are the default, with no linter.

### Closed lists with exhaustive switches

Typed BeadsHX failures are values of a closed enum, `DiagnosticCode`
([DiagnosticCode.hx](../../src/beadshx/diagnostic/DiagnosticCode.hx)). Two
`switch` expressions with no default case map each code to its ID, category,
exit status and output route. Add a code, and the program does not compile
until both switches handle it. A test (`test/diagnostics/Main.hx`) also
requires the enum to match the
[error plan](../../compatibility/error-contracts/plan.json). The enum has one
catch-all, `UnclassifiedUntypedMessage`, for failures whose source still
returns a bare message: in `src/beadshx/cli/Application.hx`, about 52 failure
sites use it, against about 110 typed ones.

Upstream builds most errors as free text (`cmd/bd/errors.go:91-97`). It does
use sentinel errors, and checks them first; when an error does not wrap the
sentinel, it falls back to searching the message:

```go
// cmd/bd/routed.go:23-31
if errors.Is(err, storage.ErrNotFound) {
	return true
}
if err != nil && strings.Contains(err.Error(), "no issue found matching") {
	return true
}
```

Upstream's product code searches error text like this in 32 places. In
BeadsHX the same decision is a switch over typed cases
(`src/beadshx/domain/PartialIssueId.hx:86-92`):

```haxe
return switch resolution {
	case ResolvedIssueId(_): null;
	case UnmatchedIssueId: IssueNotFound(input.toString());
	case AmbiguousIssueId(matches): IssueIdAmbiguous(input.toString(), matches.map(match -> match.toString()));
};
```

One function, `identifierFailureCause`
(`src/beadshx/domain/IdentifierFailure.hx`), writes each message. Commit
48e998358 moved 11 hand-copied "no issue found matching" strings in
`src/beadshx/cli/Application.hx` to it. That fixed a difference from
upstream, which quotes the ID with Go's `%q` and so escapes quotes and
control characters. Thirteen new parity cases failed before the change and
pass after it. Typing the failure forced one message function; parity then
showed what that function had to print.

The query engine shows the same pattern. Upstream's evaluator builds Go
closures and catches an unknown node only at run time
(`internal/query/evaluator.go:648-686`, `default: ... "unexpected node type"`).
BeadsHX parses a query into an enum tree
(`src/beadshx/query/QuerySyntax.hx:50-55`) and evaluates it with an exhaustive
switch (`src/beadshx/query/QueryPredicate.hx:14-21`), so the compiler checks
every case.

### No placeholder values on the failure path

Upstream's `ParseIssueType` returns `types.TypeTask` together with the error
(`internal/validation/bead.go:32-43`), and `ValidateIDFormat("")` returns an
empty ID and no error, because empty means "generate one" (`:59-62`). A caller
that forgets to check gets a plausible value. A BeadsHX parser returns
`IdentifierParse<T>`: either `Parsed(value)` or `Rejected(failure)`
(`src/beadshx/domain/IdentifierFailure.hx:10-16`). There is no value to use by
mistake.

## 2. Side effects stay at the edges

These are design choices that any language allows. Haxe enums and final
fields make them cheap.

- **Output.** Every line that `bdhx` prints goes through one `OutputPort`, to
  one adapter (`src/beadshx/cli/SystemOutput.hx`). Upstream `cmd/bd` calls
  `fmt.Print*` directly in about 2,860 places.
- **Time.** The query planner does its time work through a one-method
  interface (`src/beadshx/query/QueryTimePort.hx:26`), so tests pass a fake.
  Upstream calls `time.Now()` in the query path
  (`internal/workapi/query.go:85`).
- **Plans as data.** A query becomes a `QueryExecutionPlan` value
  (`src/beadshx/query/QueryPlan.hx`) that a test can inspect. The query tests
  (`test/query/Main.hx`) run in the Haxe interpreter: no Go build and no
  database. 22 of the 46 Haxe test programs run this way. Interpreter tests
  check Haxe behavior, not the generated Go; the parity suite checks the real
  binary.
- **Immutable records.** `typedef Issue` has only `final` fields
  (`src/beadshx/domain/Issue.hx:47-125`); upstream's `SetDefaults` changes the
  struct in place (`internal/types/types.go:491-502`). In `dep tree`, final
  nodes remove the defensive copies of upstream
  (`internal/storage/issueops/tree_walk.go:122`).

## 3. Duplicate rules become visible

Writing each rule once, as a type with a parser, showed where upstream has
two definitions that disagree. BeadsHX keeps both where upstream uses both,
explicit and tested, so its output still matches upstream command by command:

| Upstream | What differs | BeadsHX |
| --- | --- | --- |
| `internal/types/id_generator.go:60-90` and `internal/storage/issueops/create.go:585-596` | Two parsers of child IDs: for `bd-abc.` and `bd-abc.x`, one gives a child of `bd-abc` and the other gives no child. The second also reads `1x` as 1. | `HierarchicalIssueId` keeps both readings (`depth()`, `childNumber()`), pinned in `test/identifiers/Main.hx` |
| `internal/types/types.go:780-795` and `internal/utils/strings.go:5-23` | Two tables of issue-type aliases with different entries: `mr` and `mol` in one; `investigation`, `timebox`, `user-story` and `ms` in the other | `IssueType.normalize` and `normalizeIssueTypeAlias`, both tested |
| `internal/storage/dolt/history.go:18-40` and `internal/storage/domain/db/ddl.go:9-23` | Two database-name checks: one allows a hyphen and quotes with `%s`, the other refuses it and quotes with `%q` | `DatabaseName.parseServer` and `parseEmbedded` |
| `internal/validation/bead.go`, `internal/utils/id_parser.go`, `cmd/bd/close.go:756` | Three quoting styles for the same ID (`'%s'`, `%s`, `%q`) | one message function per failure |

## 4. How the project checks the port

**Checks that work in any language:**

- **Parity suite** (`scripts/beadshx/test-parity-smoke.sh`). About 4,000 cases
  run `bdhx` and the pinned upstream `bd` in fresh workspaces and compare
  stdout, stderr and the exit code. Most cases also check that `bdhx` changed
  no file in the workspace, and some compare the logical database state:
  rows, views and commit graph (`scripts/beadshx/logical-state/`). Each side
  runs in a declared, hermetic environment, and a leaked process or file
  fails the run. A full run takes more than an hour.
  ([How parity is checked](compatibility/README.md#how-parity-is-checked).)
- **Compatibility manifest** (`compatibility/manifests/beads-v1.2.1.json`).
  One record for each upstream command, and one for each known difference.
  The check fails when the code, the limits page and the manifest disagree.

**Checks that exist because the code is typed Haxe compiled to Go:**

- **Typed error plan.** `DiagnosticCode` and `plan.json` must list the same
  codes, with the same categories, exit statuses and routes.
- **Generated-code governance.** A fixture records a hash of every generated
  Go file, its Haxe owners and the compiler revision; any drift fails
  ([generated code](generated/README.md)).
- **Handwritten Go may only shrink.** The remaining Go islands are counted;
  a gate fails if they grow, and a dependency-graph check requires each Go
  package in `bdhx` to be generated, runtime, standard library or third-party
  ([ADR 0010](decisions/0010-zero-handwritten-go.md)). The islands went from
  3,179 non-test lines (commit 3c4763eca) to 2,667 non-test lines in 11 files
  (commit 1112c0862).

The checks also catch what the translation itself breaks. Parity found a
JSON runtime that did not escape `<`, `>` and `&` as Go does (c85467a79), a
change in float formatting (fd3bf4d40), and string code that replaced invalid
UTF-8 bytes (296864f95). They found upstream quirks too: reads that write
(`types` commits a schema backfill; `show` writes `.beads/last-touched`), and
a parent-child cycle on which upstream's list tree never stops (5257af6fd).

## 5. Why this suits AI-assisted engineering

Typed compile errors and the parity oracle let an agent find and fix its own
mistakes before a person reviews the work. AI agents wrote about nine in ten
commits since v1.2.1, under the owner's direction and review (counted from
the agent trailers on non-merge commits). Commit share is not code share, but
it shows how the work was done. Typed Haxe helps an agent in four ways:

1. **Exact, early feedback.** A type error names the line and the mismatch.
   A wrong result at run time names neither.
2. **A map of each change.** An exhaustive switch lists every place a new case
   must reach. The doc comment of `DiagnosticCode` names them.
3. **Checkable sources.** The documentation cites the upstream rule it ports:
   551 `file.go:line` references in 106 Haxe files. A reviewer, human or
   agent, can check each rule against the source. No tool checks these
   references yet.
4. **An objective target.** The parity suite decides whether a change matches
   upstream. No reviewer has to guess what upstream would print.

The rest of the pipeline refused real mistakes as well. The Windows build of
the generated Go refused a draft that used `syscall.Stdout`, which is a
`syscall.Handle` on Windows (23dd90915). The `golangci-lint` import rules
refused a generated module that imported the database layer outside the
storage adapters (dc1b922b8). The project rules ([AGENTS.md](../../AGENTS.md))
keep agent work checkable: no `Dynamic`, a failing test first, compiler gaps
fixed in the compiler, and generated Go never edited by hand.

## 6. A better compiler as a side effect

BeadsHX is the main real-world test of reflaxe.go. The loop:

1. BeadsHX hits a compiler defect.
2. The defect is reduced to a small test with no BeadsHX code, which fails
   before the fix.
3. The fix passes the compiler's full test suite (563 snapshot tests and
   more) and its CI.
4. BeadsHX is regenerated with the fixed compiler. The output is either
   byte-identical, or it changes and passes the build, parity and lint runs.
5. BeadsHX moves its compiler lock, and removes any workaround.

The program ledger (`engdocs/beadshx/program/ledger.tsv`) records more than
20 compiler lock updates. Compiler history records more than 15 defects that
BeadsHX found and the compiler fixed, most with a regression test. Among them:
a generated-Go panic on a null enum payload (80531f9b), a missing return
after an exhaustive switch (555114a7), and an import kept because of quoted
text, which broke the Go build (88b157eb). BeadsHX also drives compile-speed
work. One round cut the Haxe compile step of BeadsHX from 192.7 s to
127.7 s, the median of four paired runs on a loaded machine (reflaxe.go
ce8cd203).

## 7. What it costs

- **`bdhx` is read-only for now.** It runs the read commands; writes come
  with later milestones. Every comparison on this page sets a partial port
  against a full issue tracker.
- **The typed domain is new.** The identifiers and the issue model are
  defined and tested, but most commands do not use them yet; 248 `String` ID
  parameters remain outside the domain.
- **Some failures are still bare messages.** About a third of the failure
  sites in the command layer use the catch-all diagnostic.
- **Some untyped code remains.** About 40 `Array<Dynamic>` values carry SQL
  arguments at the Go `database/sql` boundary; reflaxe.go PR #164 adds the
  typed `...any` that replaces them. The rule against untyped code is
  enforced by review until its CI check lands (BHX-M04-11). Haxe null safety
  is not enabled, so `Null<T>` documents intent but is not checked.
- **The code is not always smaller.** Code lines, without comments or tests:

  | Feature | Upstream Go | BeadsHX Haxe |
  | --- | --- | --- |
  | `count` | 611 | 402 |
  | `query` | 1,820 | 1,688 |
  | `dep tree` | 486 | 400 |
  | `ready` | 1,035 | 1,191 |

  Upstream counts include code paths that BeadsHX does not port yet, such as
  server mode. The Haxe code has slightly fewer comment lines per code line
  than upstream (0.24 against 0.28).
- **The command layer is one large file.** `src/beadshx/cli/Application.hx`
  has about 9,900 lines and still needs splitting.
- **Matching Go exactly costs code.** Haxe `Int` is 32-bit, so 64-bit values
  need helper types. Go's unstable sort is reimplemented so that output order
  matches. Haxe has no `defer` and no error operator, so closes and early
  returns are written out.
- **The generated Go is large and not for reading.** It is about four times
  the size of the Haxe source, uses runtime helpers instead of plain Go
  structs, and has no line directives, so a Go stack trace points at
  generated files.
- **The checks take time.** A full parity run takes more than an hour, and
  interpreter tests do not run the generated Go.
- **The compiler is young.** BeadsHX still finds defects in it, and each
  update of the compiler lock touches about 15 files.
- **Handwritten Go remains.** 2,667 non-test lines in 11 files serve
  server-mode, proxied and `--global` reads, until the Haxe server session
  replaces them.
- **Not measured yet.** Runtime speed and binary size against upstream are
  planned for M17.
