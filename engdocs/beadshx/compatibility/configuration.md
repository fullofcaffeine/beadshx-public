# Configuration

This page describes how `bdhx` reads settings, the `config` commands, and the
warnings that upstream `bd` v1.2.1 prints about configuration. For the
differences that remain, see [Limits](limits.md). The
[Workspace discovery](workspace-discovery.md) page explains the words
"lookup", "setup" and "redirect" that this page uses.

## The .beads/.env file

Like upstream, `bdhx` loads the `.beads/.env` file of the selected workspace
before it reads any setting. A variable in that file counts as if it were set
in the environment, but a variable that the environment sets, even to an
empty value, keeps its value. This applies to the `BD_*` settings, such as
`BD_JSON` and `BD_LIST_LIMIT`, and to `BEADS_*` variables, such as
`BEADS_MAX_ROWS` and `BEADS_DOLT_SHARED_SERVER`.

Which file loads follows upstream:

- When no `-C`, `BEADS_DIR`, `BEADS_DB` or `BD_DB` selects the workspace,
  `BEADS_DIR`, `BEADS_DB` and `BD_DB` in the `.env` file of the workspace
  found from the current directory can select another workspace first. Then
  `bdhx` loads the `.env` file of the directory that upstream sets up first.
- For `where`, `version` and help pages, a `--db`, `BEADS_DB`, `BD_DB` or
  `db` setting path selects it, also when a workspace is found from the
  current directory.
- For a command that reads the database, a `--db` path or the `db` setting
  selects it, or else the workspace found, or else a `BEADS_DB` path.
- For a redirect, this is the file of the target. For a redirect chain, a
  command that reads the database also loads the file of the second target
  after it, as upstream's second setup does, and `where` loads it after its
  first setup; with `-C`, only the second target's file loads.

The file has the same format as upstream's `gotenv`: `KEY=value` or
`KEY: value` lines, an optional `export`, `#` comments, single or double
quotes and `$VAR` expansion. If one line is not valid, `bdhx` ignores the
full file, and prints no warning. Like upstream, `bdhx` keeps the bytes of a
value that is not valid UTF-8 as they are.

## Config commands

- `config get <key>`, `config list` and `config show` (also `--source`) read
  the database `config` table, `config.yaml`, `config.local.yaml`, the user
  `config.yaml`, `BD_*` variables and the defaults, in upstream's order.
  `config show` also
  lists the `.beads/metadata.json` fields, git's `beads.role` and
  `BEADS_MAX_ROWS`, and leaves out the `kv.` rows. Like upstream, these
  commands print secret values in full, without redaction.
- Like upstream, `config get` and `config show` read the per-machine keys
  `metrics.*` and `node_id` from the user `config.yaml` alone, and give that
  file as their source. A project `config.yaml` that sets such a key does not
  count. A key written whole, such as `metrics.endpoint: ...`, comes before
  the nested form, and a null value reads as not set. `config show` lists
  such a key only when the user `config.yaml` sets it.
- `config validate` checks the values in `config.yaml` and
  `.beads/metadata.json`, and the sync settings (`federation.remote`, its URL
  and allowed patterns, and `federation.sovereignty`). In an embedded
  workspace, upstream's remote check tries to connect to `127.0.0.1:0`;
  `bdhx` makes the same attempt and prints the same error. A `config.yaml` in
  the Dolt directory that Dolt can read sets the server port, to 3306 when
  the file names none.
- `config drift` checks the git hooks, the Dolt remote and the Dolt server
  state.

`config validate` and `config drift` also run with `--json`, and neither
writes. The `config` subcommands that write are not available yet (see
[Limits](limits.md)).

## Config file warnings

Like upstream, `bdhx` prints `Warning: failed to initialize config: <error>`
first when a `config.yaml` file that it loads at start does not parse. Then
it prints `Warning: failed to reinitialize config for selected beads dir:
<error>` each time upstream sets up the selected workspace and one of its
config files does not parse: `.beads/config.yaml`,
`.beads/config.local.yaml` or the user `config.yaml`. That is once for
`version`, the root help and `bd help <command>`, and twice for `where`. It
is twice for every command that reads the database, or once when a `--db` or
`BEADS_DB` path selects the database or upstream finds no database. A `--db`
value that names a database is not a path, so it gives two warnings. A
`--help` flag prints no warning.

The first setup then prints the shared-server notice. In a redirect chain,
the two setups take the two targets, and each setup reads the config files of
its own target. The notice then comes from the first setup whose target's
`.beads/metadata.json` pins `dolt_mode` embedded.

A `.beads/metadata.json` load error stops the first setup after its warning.
Upstream then runs the command with the settings that loaded, and so does
`bdhx`, for every command that reads the database too. `where` still prints
the issue prefix from the embedded database, as upstream does.

## Debug lines

When `BD_DEBUG` is set to a value that is not empty when the process starts,
upstream prints debug lines on stderr, and so does `bdhx`. A `BD_DEBUG` value
in `.beads/.env` does not count. The lines are:

- Each config load prints a line for each file that it reads:
  `Debug: loaded config from <path>` for the first file,
  `Debug: merged config from <path>` for each other file, and
  `Debug: merged local config from <path>` for `config.local.yaml`. Without
  a `config.yaml` file, the load prints
  `Debug: no config.yaml found; using defaults and environment variables`. A
  file that does not parse ends the lines of its load, before the config
  warning. Every command loads at its start, also a command that does not
  parse. Each setup of the selected workspace loads again, so these lines
  come at the same points as the config warnings above. A path has the name
  that the setup gives the directory, so a relative `--db` path or
  `BEADS_DIR` gives relative paths.
- Before the store opens, one line tells how the database was chosen:
  `Debug: config discovery at <dir> -> metadata=false (...), config.yaml=...`
  before the warning for a workspace without `.beads/metadata.json`, and
  `Debug: metadata loaded without dolt_database; using default database
  name "beads" at <dir> -> ...` when `.beads/metadata.json` has no
  `dolt_database` and `BEADS_DOLT_SERVER_DATABASE` is not set. The line
  gives Go's error of the check of each file, or `<nil>`.
- After a command that succeeds, outside strict read-only mode, the
  maintenance steps log what they skip. With `BD_GIT_HOOK=1`, the backup
  prints `backup: skipping — running as git hook`. A command that is not one
  of upstream's read-only commands, such as `version`, `where`, `status` or
  `bd help`, also prints `auto-export: skipping — running as git hook` with
  `BD_GIT_HOOK=1`. Such a command prints
  `dolt auto-push: skipped (sandbox mode)` after `--sandbox`, but only when
  it opened the store, or else `dolt auto-push: skipped (dolt.local-only=true)`
  when that setting is on.
- When a read of `ready --explain` after its blocked list fails, it prints
  `warning: failed to get dependency counts: <error>` or a similar line for
  that read. As in upstream, these lines have no line feed at the end.

For the debug lines that are still different, see [Limits](limits.md).

## Verbose mode

`--verbose` (`-v`) turns on the same debug lines as `BD_DEBUG`, in upstream
and in `bdhx`. The flag takes effect when the command starts to run, so the
lines of the config load at the start do not print. The lines of each setup
and of each later step print. A `--help` flag, a command group such as
`bd label`, a flag error and a failed argument check do not run the command,
so they print no lines. `bd help <command>` and the root command do.

Before the debug lines of the setups, the command prints a line for each
setting that a flag or a variable overrides:

- For `--json` (and `--format` of the root command), `--readonly`, `--db`,
  `--actor` and `--dolt-auto-commit`, when a config file or a `BD_` or
  `BEADS_` variable also sets the setting:
  `Config: json overridden by command-line flag (was: false from config file,
  now: true)`. A `--db` value that names a database, not a path, shows as
  an empty value.
- For each key that a config file sets and a `BD_` or `BEADS_` variable also
  sets: `Config: list.limit overridden by environment variable (was: <nil>
  from config file, now: 3)`. The value is the value that the setting then
  has. Only a `BD_` variable changes it, except for `identity` and
  `node_id`, which `BEADS_IDENTITY` and `BEADS_NODE_ID` also change.

These lines use the config of the load at the start. A variable that only
the workspace's `.beads/.env` sets does not count, because that file loads
later. The lines do not print when the `-C` directory fails or when
`BD_BACKEND` stops the command. Upstream prints the lines of each list in
an order that changes from run to run. `bdhx` prints the flags in the order
above and the keys in alphabetical order, which is one of those orders.

## Permission warning

Like upstream, each setup also prints `Warning: <dir> has permissions 0755
(recommended: 0700). Run: chmod 700 <dir>` on stderr when group or others
have a permission bit on the selected directory. An execute bit alone, as in
`0711`, also counts. The mode shows as four octal digits. The warning comes
after the config warning of the setup and before its shared-server notice or
`.beads/metadata.json` warning, also with `--json`. `bdhx` only reads the
mode; it does not change it.

`<dir>` is the directory as that setup names it:

- A `--db` path, and a `BEADS_DB`, `BD_DB` or `db` setting path for `where`,
  `version` and help pages, give it as the path gives it, for example `.`
  for `--db .beads` when `.beads` has no `metadata.json`.
- For a command that reads the database, a `BEADS_DB` path gives the
  absolute path.
- When `.beads` is a symbolic link, the second setup of such a command names
  the target, and so does the second setup of `where`, which then prints the
  target as the workspace path. With `-C`, both setups of `where`, `version`
  and help pages name the target.
- When a `db` setting selects the directory of `where`, its second setup
  names the absolute path.

## Deprecated dolt_server_port

Like upstream, a command that reads the database prints upstream's
three-line `Warning: dolt_server_port in metadata.json is deprecated ...` on
stderr, also with `--json`, when it takes the Dolt server port from
`dolt_server_port` in `.beads/metadata.json`. This happens when that port is
more than 0 and no earlier source gives a port: `BEADS_DOLT_SERVER_PORT` (any
number), a port more than 0 in `.beads/dolt-server.port`, a `config.yaml`
file in the Dolt directory, or a `dolt.port` setting more than 0. The warning
comes before the output and the errors of the command, and the exit code
does not change. `where`, `version` and help pages print no warning.
