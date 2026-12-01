# Compatibility exception policy

The completion definition in `beadshx-complete-port-prd.md` is the program
contract. Missing evidence is not a green result, and a milestone cannot infer
completion from a successful build or a smaller workflow profile.

An exception must be a visible compatibility divergence. It records:

- affected command, capability, state, mode, and platform;
- user and migration impact;
- reproducing fixture and tests;
- reason the pinned upstream behavior is not implemented unchanged;
- requester disposition and decision date;
- owner, review trigger, and removal or renewal condition;
- rollback and upstream fallback procedure.

Exceptions live in the compatibility manifest and generated report. They do
not hide an unknown or delegated surface, broaden another platform's evidence,
or waive production-data safety, native readback, licensing, provenance, or
recovery requirements.

## Recorded exceptions

These records are the approval source that the waivers cite. The manifest
holds the operational detail.

### Legacy-only workspaces refuse store commands

- **Scope:** `bdhx where` and every command that reads the database refuse to
  run in a workspace whose `.beads` directory has a valid legacy `config.json`
  and no `metadata.json`. They exit 1 with `Error: <command> is not available
  yet when the workspace has only a legacy config.json in this build`.
  Upstream bd v1.2.1 rewrites the file as `metadata.json` and runs the
  command. `bdhx` writes nothing.
- **Decision:** approved by the owner, fullofcaffeine, on 2026-11-22,
  including the refusal wording and the removal milestone (beadshx-m08-03.3).
- **Removal:** when M12 ports the legacy config migration. Review when M12
  starts.
- **Details:** waiver `waiver:legacy-config-refusal` in the compatibility
  manifest holds the affected commands, tests, rollback and fallback.

### `bdhx snapshot` is a hidden BeadsHX extension

- **Scope:** a hidden command, `bdhx snapshot`, that upstream bd v1.2.1 does
  not have. In an embedded workspace it prints a read-only task snapshot on
  stdout, schema `beadshx-task-snapshot/1`, and writes nothing. The root help
  stays byte-equal to upstream.
- **Decision:** approved by the owner, fullofcaffeine, on 2026-11-22, as spec
  v1 of BHX-M08-09, including the name, the hidden command and the all-issues
  record set.
- **Removal or review:** rename the command if upstream takes the name. Review
  when the Caf consumers start to read the artifact, and before any change of
  the format, which needs a new `_schema` number.
- **Details:** waiver `waiver:snapshot-extension` in the compatibility
  manifest holds the format, tests, rollback and fallback.
