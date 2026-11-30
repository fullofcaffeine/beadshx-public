# Query extern audit

These reports are the deterministic `goextern` fallback output for the Go
packages used by the Haxe-owned query slice and its time parser. They were
generated with the haxe.go commit locked in `upstream/locks/haxe-go.json`:

```text
context
time
github.com/olebedev/when
github.com/olebedev/when/rules
github.com/olebedev/when/rules/en
github.com/olebedev/when/rules/common
github.com/steveyegge/beads/issueops
```

The query path uses precise externs for `context.Background`, the selected
`time` functions, and `issueops.Reader.List`. The time parser
(`src/beadshx/timeparsing/TimeParsing.hx`, ported from upstream
`internal/timeparsing`) also uses precise externs for `when.New`,
`(*when.Parser).Add`, `(*when.Parser).Parse`, `when.Result.Time`, `en.All`
and `common.All`. Whole-package reports for `context`, `time`, `issueops` and
the `when` packages also include APIs that query does not call, such as
callbacks and channels; their presence does not authorize `Dynamic` in the
application. The generator omits `when.Result.Time`, a named value field, and
package variables such as `en.All`; the authored externs bind them with
`@:go.valueField` and a static variable.

One handwritten Go projection remains: `readonlyfacade.ProjectQueryPage`.
The issueops report records why the full row graph is not a safe direct extern:
`IssueWithCounts` embeds an issue pointer, and the reachable issue record has
pointer, slice, map, and named-value fields that the generator deliberately
omits. The projection copies those fields only. It does not parse the query,
filter, sort, page, choose defaults, render, open a route, or write state.

Regenerate each report with `.toolchains/haxe.go/tools/goextern`, the repository
as `--dir`, `beadshx.audit` as `--haxe-package`, and a disposable or ignored
`--out` directory. Pass the corresponding file here as `--dynamic-report`.
Review generated externs and every fallback before accepting changed bytes.
