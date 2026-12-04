# Output

This page describes how `bdhx` chooses and formats its output: JSON, agent
mode for AI agents, and colors. All of it matches upstream `bd` v1.2.1. For
the differences that remain, see [Limits](limits.md#commands-and-output).

## When commands print JSON

Like upstream, every command prints JSON, exactly as with `--json`, when
`json: true` is set in `config.yaml`, `config.local.yaml` or the user
`config.yaml`, or when `BD_JSON` is true. `BD_JSON` is true for `1`, `t`,
`T`, `true`, `True` and `TRUE`, and false for any other value. An empty
`BD_JSON` is ignored. `BD_JSON` outranks the files, and `--json`,
`--json=false` and `--format` outrank both. The `--format` flag of `list` and
`dep tree` does not count, but `--format json` always selects JSON. Help
pages, `--version` and flag errors stay text.

## JSON records

Like upstream, each issue record in JSON output has every field of upstream's
issue record, in upstream's order. Fields that are empty are left out, as
Go's `omitempty` rule does. This applies to `list`, `children`, `query`,
`search`, `ready`, `blocked`, `show` (also `--children`, `--refs` and
`--thread`), `dep list`, `dep tree`, `graph` and `stale`:

- The `labels`, and the `dependencies` of `list`, come after
  `original_size`, as in upstream.
- `show` prints each dependency and dependent as a whole issue record with
  its dependency fields.
- The records of `show --thread` and `stale` include the issue's labels.
- `show --children`, `show --refs` and the `--mol`, `--gated` and `--explain`
  views of `ready` print their keys in sorted order, as upstream does,
  unless `BD_JSON_ENVELOPE=1` is set. `list --skip-labels` also keeps
  upstream's sorted keys.

Go's `encoding/json` refuses JSON nested deeper than 10000 levels. Dolt keeps
that limit for issue metadata: it does not store deeper metadata, and it cannot
read back a deeper value that its JSON functions build. Upstream then checks
the whole JSON output with the same limit, so the containers around an issue
record count too. Like upstream, a JSON view fails with
`Error: encoding JSON: invalid character '[' exceeded max depth` when the
metadata and the containers around it pass 10000 levels. The character is `[`
or `{`, the one that opens the first container past the limit. In the array
of `list`, `show` or `query`, metadata nested 9999 levels fails. In the object
of `list --skip-labels`, 9998 levels fail. The human views and the metadata
filters of `query` read metadata nested 10000 levels as upstream does.

An empty result prints `[]`, also for `stale`, `ready --explain` and its
`ready` and `blocked` lists. `count` with a `--by-*` flag keeps its grouped
form when no issue matches: `Total: 0`, or `{"groups": [], ...}` in JSON.

## Read errors

When a read of the database fails after the store opened, `bdhx` reports
the error where upstream does:

- `count`, `stale`, `query` and `ready` (also `--explain`, `--gated` and
  `--mol`) print upstream's JSON object with the error on stdout under
  `--json`. Without `--json`, they print `Error: ` and the error on stderr.
- `list` and `search` print `Error: ` and the error on stderr, also under
  `--json`.
- `ping` gives the reason `query failed: ` and the error. It prints
  `Error: bd ping: <reason> (<time>ms)` on stderr, or under `--json` a JSON
  object with `error`, `status` (`error`) and `total_ms` on stdout. Like
  upstream, its query is `SearchIssues` with a limit of one, so the error
  has upstream's words.
- `config get` also fails when the rows do not close after it read the
  value, as Go's `Row.Scan` does.
- The text views of `show` (also `--watch` and `--thread`) print an issue
  without the parts whose read failed, such as its dependents or its
  comments, as upstream does. `show --json` stops at the first issue whose
  details it cannot read and prints only the error.
- `graph` leaves out an `external:<project>:<id>` dependency when the read
  of the issue that `<id>` names fails, as upstream does.
- `ready --gated` searches the closed gates first and then reads the ready
  issues, and puts upstream's `searching closed gates: ` or
  `getting ready work: ` before a failed read. Then it reads the hooked
  issues, each gate's dependents, the molecules of the ready steps and each
  molecule with reads of their own, and skips each read that fails, as
  upstream does. `ready --mol` puts
  `loading molecule: failed to get template: ` before a failed read of the
  molecule, also when only its exact ID cannot be read. Then it reads the
  molecule as upstream does, one read for each parent's dependents, its
  hierarchical children and each issue's dependencies, and puts
  `loading molecule: failed to get dependents of <id>: ` or
  `failed to get dependencies for <id>: ` before a failed read.
- `ready --explain` reads the ready issues and then the blocked issues, and
  stops at a failure of either with upstream's words. Its later reads, of
  the ready issues' counts and dependencies, the cycles and the blockers,
  leave their part of the explanation empty when they fail, as upstream
  does.
- `search` checks `--status` before its other flags, as upstream does, so a
  bad date or priority fails before the search reads.
- `search` and `label list-all` find the issues with upstream's
  `SearchIssues`, so a failed search has upstream's words. Then `search`
  reads the labels and, under `--json`, the dependency and comment counts,
  one read each, as upstream does. When one of these reads fails, the issues
  are printed without its values, and under `--json` upstream's
  `Warning: failed to get labels: `, `dependency counts: ` or
  `comment counts: ` line comes first on stderr.
- `dep list` with several IDs, and the search of a partial issue ID, read
  with upstream's queries, so a failed read has upstream's words.
- The lookup of an issue ID ignores a failed read of the exact ID and of the
  ID with the prefix, as upstream's `ResolvePartialID` does. A failed ID
  search then prints `failed to search issues: ` and the error, and an ID
  that the search does not find is not found, so routing comes next.

A store that does not open fails before the command reads, also under
`--global` outside shared-server mode: `bdhx` then prints `Error: ` and the
error on stderr, as upstream's pre-run does.

## Agent mode

Like upstream, `bdhx` has an agent mode for output that AI agents read.
`BD_AGENT_MODE=1` or any `CLAUDE_CODE` value that is not empty turns it on,
also from the `.beads/.env` file. In agent mode:

- The flat `list` view (`--flat`, also with `--long`) prints one
  `ID: Title` line for each issue. A dependency note in parentheses follows
  when the issue has a parent, a blocker or a dependent. The view prints no
  status icon, priority, type, labels or `--skip-labels` footer.
- When stdout is a terminal, `list` shows 20 issues by default instead of 50.
- `show` prints Markdown text as it is stored, without wrapping.
- The tree view of `list`, `--format` and `--json` do not change.

## Colors

Like upstream, these commands print colors: `list` (every text view, also
`children` and `--watch`), `ready` (the default, `--pretty` and `--plain`
views and their notes), the `query` list, `show` (every text view, also
`--short`, `--children`, `--refs`, `--thread` and `--watch`), `blocked`, the
`--explain`, `--mol` and `--gated` views of `ready`, `dep list`, `dep tree`,
`dep cycles`, `graph` (every text view, also `graph check`), `history`,
`label list`, `label list-all`, `stale`, `orphans`, `status` (also `stats`),
`statuses` and `ping`. Like upstream, `dep tree` prints the `[READY]` and
`[BLOCKED]` marks in bold also when colors are off.

Colors are on when stdout is a terminal, or when `CLICOLOR_FORCE` has any
value that is not empty, also `0` and also with `TERM=dumb`. Colors are off
when `NO_COLOR` is not empty, `CLICOLOR=0` or `BD_GIT_HOOK=1` is set, `TERM`
is `dumb` (without `CLICOLOR_FORCE`), or `--no-color` is given. `bdhx`
decides this from the environment at start, as upstream does, so a value
from the `.beads/.env` file does not change it.

The colors are upstream's 24-bit Ayu colors, whatever `TERM` says, and the
`lipgloss` library prints them. When stdin and stdout are both terminals,
`bdhx` asks the terminal whether its background is dark or light; otherwise
it uses the dark colors. Also when colors are off, `bdhx` changes each tab to
four spaces in the parts that upstream styles, such as the title of a closed
issue.

Like upstream, `bdhx` asks the terminal for its background once per run,
when it starts with colors on: before any other output, for every command,
also for one that prints no color, and also with `--no-color`. The question
is an OSC 11 query and a DA1 request, written to stdin and, when stdin gets
no answer, again to stdout. A terminal that does not answer makes the command
wait up to 2 seconds for each, so about 4 seconds in all.

The Markdown text of `show` (descriptions, design, notes, acceptance
criteria, comments and long close reasons) and of `comments` goes through
upstream's `glamour` renderer. With colors on, it uses glamour's dark style,
which `GLAMOUR_STYLE` can change; with colors off, its plain style. The
renderer's OSC 8 hyperlinks stay when `FORCE_HYPERLINK` is set to a value
other than `0`, or when stdout is a terminal that upstream knows supports
them (for example `TERM_PROGRAM=vscode` or `WT_SESSION`). `NO_COLOR`,
`CLICOLOR=0`, `BD_GIT_HOOK=1` and `TERM=dumb` remove them.
