# Error compatibility plan

BeadsHX classifies a process result from the complete observation, not from
the exit number alone. The observation includes the command profile, scenario,
exit status, stdout, stderr, and persistent-state result.

This rule matters because pinned Beads uses the same number for different
meanings. Exit 1 covers most failures. Exit 2 can mean a list-flag conflict, a
row-cap refusal, or a sync conflict. Exit 0 can include a partially successful
batch that changed only some requested issues.

[`plan.json`](plan.json) records:

- a closed external class vocabulary that does not expose Go error types;
- the fixed and command-local exit observations in Beads v1.2.1;
- the inherited stdout and stderr routing mechanisms;
- representative semantic, usage, conflict, cancellation, and partial-result
  cases;
- explicit storage, deadline, internal-defect, and signal gaps; and
- the typed diagnostic codes of the BeadsHX candidate (`diagnosticCodes`).

Exact diagnostic bytes and JSON shapes remain with the M02-02 output plan.
M02-03 interprets those observations. Candidate execution and post-state
comparison remain with M06. A pending candidate or gap is not compatibility
coverage.

## Diagnostic codes

The plan status is `implemented`: the candidate reports each expected failure
as a typed diagnostic (BHX-M07-06). The `implementation` record names the
Haxe sources and the contract test.

- Each code in `diagnosticCodes` has a stable id of the form
  `<category>.<name>`. Never reuse or rename an id.
- Each code names one category of `diagnosticCategories`. The category gives
  the semantic class. The `unclassified` category has no class: its code marks
  a failure whose source still returns a bare message.
- Each code names one exit observation, which gives the exit status, and the
  diagnostic routes of its presentations.
- A code with `"emitted": false` reserves an upstream failure that the port
  has not reached yet, such as the update stale guard.

`test/diagnostics` checks that this list equals the Haxe catalog, in the same
order, and pins the bytes of a sample of presentations. The representative
cases and the gaps above stay pending until M06 runs them.

## Local validation

Run:

```sh
npm run test:error-contracts
```

The check reads repository files and the local Git object database. It does
not require `gh`, GitHub Actions, Docker, or network access.
