# ADR 0010: Zero handwritten Go in the bdhx release

Status: accepted by the owner, fullofcaffeine, on 2026-11-29. This record
supersedes the "Island policy" section of ADR 0009. The write-path decision of
ADR 0009 and all of ADR 0008 stand.

## Context

On 2026-11-29 the owner set the goal beadshx-93q9: a complete 1:1 port of Beads
v1.2.1 in Haxe, with no handwritten Go. All handwritten Go islands under
`internal/beadshx/` are to be removed and moved to Haxe. When haxe.go cannot
express a boundary, the compiler is fixed first (haxe_go-4etb).

ADR 0009 froze the islands as shrink-only scaffolding but did not set zero as
the target. The owner approved the decisions below on 2026-11-30, after a
design review (beadshx-93q9.1).

## Decision

1. **Target.** The bdhx release contains no handwritten Go.
   `internal/beadshx` ends empty and is deleted.
2. **Scope.** The rule covers every Go package in the dependency graph of the
   bdhx main package (`go list -deps`). Each package must be Go that haxe.go
   generated from authored Haxe, the haxe.go runtime that the compiler copies
   unchanged, the Go standard library, or an independent third-party module.
   No upstream Beads package may be in the graph.
3. **Outside the scope.** The upstream Beads tree stays as the pinned oracle
   and porting source and builds only `bd-upstream`. Go tools under
   `scripts/beadshx` are development tools; bdhx must not import them. An
   island's Go tests are deleted with the island, after their checks move to
   Haxe contract tests or parity cases.
4. **Until zero.** Rules 2 to 5 of ADR 0009 apply to every island under
   `internal/beadshx`. No new Go file may be added there or anywhere in the
   scope of clause 2.
5. **Server remainder.** The server, proxied, `--global` and shared-server
   reads of `readonlyfacade` may stay until the Haxe server session replaces
   them. Embedded reads and all writes are Haxe-only. The goal beadshx-93q9
   stays open while any island line remains.
6. **Missing boundary.** When haxe.go cannot express a boundary, fix haxe.go
   (ADR 0008). The admission test of PRD section 10.2 is the form for an
   exception. Each exception needs a new owner decision. None is admitted.
7. **Random upstream order.** Where upstream's output order comes from Go map
   iteration, bdhx prints one fixed, documented order of the same items, and
   the parity test compares that part without order. The compatibility
   manifest records each site with its upstream source line. A site needs an
   owner question only if the order can change what is written to the
   database.
8. **Builds.** CGO and no-CGO both stay supported targets. The no-CGO parity
   lane (beadshx-m02.8) starts when the Haxe server session exists. Until
   then, CI proves only that the no-CGO build compiles and passes a smoke run.
9. **Module path.** The repository module stays `github.com/steveyegge/beads`
   while the upstream tree is the oracle. Before release qualification
   (beadshx-m16-06), bdhx's generated Go moves to its own Go module, so that Go
   refuses any import of an upstream internal package.
10. **PRD.** This record does not edit the PRD, whose bytes
    `beadshx-prd-sha256.txt` locks. It governs over sections 10.2 and 10.2.1
    where they allow a native Go island or facade, and over every PRD line that
    says "facade" or "typed Go adapter", including BHX-M08-03, BHX-M09-01 and
    line 53.

## Enforcement

`scripts/beadshx/island-guard` fails on any new Go file under
`internal/beadshx`, keeps lines and imports shrink-only, and reports the
remaining islands. A dependency-graph check enforces clause 2. The count of
externs over upstream Beads packages may only fall.

## Answers to the open questions on beadshx-m09.1

The owner answered the three 2026-11-26 questions on 2026-11-30:

1. The rule covers every island under `internal/beadshx`.
2. Updating the compatibility pages satisfies "README update". README.md
   changes only when its "Main limits" list changes.
3. ADR 0008, ADR 0009 and this record govern over all PRD facade wording.
