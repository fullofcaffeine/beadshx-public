# Caf workspace and provider assets

Caf-facing descriptors record authored workspace layout, continuation profiles,
source identity, capabilities, effect upper bounds, fallback, and evidence
expectations. They do not claim installation, activation, host state, task
state, command success, or receipt success.

- `workspace.cml.json` declares `beadshx` as a zero-Haxe sibling Caf workspace
  (`caf:workspace:beadshx:root`) using the starter managed-workspace bootstrap
  policy while preserving the repository's hand-written `AGENTS.md`.
- `continuation.cml.json` declares the repo-local `beadshx-fleet` continuation
  profile (Train Integrator coordinator, file-disjoint domain worker lanes, and
  `haxe.go` liaison) for read-only `caf fleet apply` reconciliation.
- `providers/beadshx-task-port.intent.json` is authored intent for a future Caf
  provider candidate. It is not a Caf module manifest or provider selection. No
  runtime or package input reads any file under `caf/`. Delete these files and
  BeadsHX behavior stays the same.

Run `npm run test:caf-intent` to validate the provider intent boundary. The
check also rejects unknown effects, observed state, local paths, and any build
reference to the descriptor.
