#!/usr/bin/env bash
set -uo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
# shellcheck source=../../.buildflags
source "$repository_root/.buildflags"
command_name="${1:-}"
log_root="$repository_root/build/evidence/commands"
go_toolchain="$(jq -er '.common.go' \
	"$repository_root/engdocs/beadshx/program/toolchain-locks.json")"
export GOWORK=off
export GOTOOLCHAIN="$go_toolchain"

usage() {
	printf 'usage: %s {setup|bootstrap|generate|build|oracle|inventory|inventory-check|output-contracts|error-contracts|storage-contracts|effect-contracts|daily-workflow|native-pressure|schema-migrations|compatibility-manifest|test-focused|generated|identity|caf-intent|parity|test|ci-local|format|lint|package|clean}\n' "$0" >&2
}

if [[ $# -ne 1 ]]; then
	usage
	exit 2
fi

run_command() {
	case "$command_name" in
	setup) "$repository_root/scripts/beadshx/setup-haxe.sh" ;;
	bootstrap) "$repository_root/scripts/beadshx/check-bootstrap.sh" ;;
	generate) "$repository_root/scripts/beadshx/generate-source.sh" ;;
	build) "$repository_root/scripts/beadshx/build-generated.sh" ;;
	oracle) "$repository_root/scripts/beadshx/build-upstream-oracle.sh" ;;
	inventory)
		(
			cd "$repository_root"
			go run ./scripts/beadshx/command-inventory --repository "$repository_root"
		)
		;;
	inventory-check) "$repository_root/scripts/beadshx/test-command-inventory.sh" ;;
	output-contracts) "$repository_root/scripts/beadshx/test-output-contracts.sh" ;;
	error-contracts) "$repository_root/scripts/beadshx/test-error-contracts.sh" ;;
	storage-contracts) "$repository_root/scripts/beadshx/test-storage-contracts.sh" ;;
	effect-contracts) "$repository_root/scripts/beadshx/test-effect-contracts.sh" ;;
	daily-workflow) "$repository_root/scripts/beadshx/test-daily-workflow.sh" ;;
	native-pressure) "$repository_root/scripts/beadshx/test-native-pressure.sh" ;;
	schema-migrations) "$repository_root/scripts/beadshx/schema-migration-graph.sh" check ;;
	compatibility-manifest) "$repository_root/scripts/beadshx/check-compatibility-manifest.sh" ;;
	test-focused)
		"$repository_root/scripts/beadshx/test-data-safety.sh" &&
			"$repository_root/scripts/beadshx/test-toolchain-locks.sh" &&
			"$repository_root/scripts/beadshx/test-oracle-manifest.sh" &&
			"$repository_root/scripts/beadshx/test-m09-qualification-verifier.sh" &&
			"$repository_root/scripts/beadshx/test-bdhx-entrypoint.sh" &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/query/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/stored_metadata/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/json_integer/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/ready/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/relation/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/dep_list/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/dep_cycles/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/dep_tree/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/graph/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/types_statuses/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/config/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/agent_output/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/list_format/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/list_tree/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/workspace_gate/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/toolchain_schema_pin/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/note_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/lifecycle_ops/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/todo_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/export_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/import_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/maintenance_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/hooks_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/init_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/backup_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/dolt_remote_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/dolt_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/sync_loop/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/vc_commands/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/conflicts_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/merge_slot_autopush/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/reset_view/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/prime_context_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/delete_hierarchy/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/rename_duplicates/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/doctor_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/doctor_slice2/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/migrate_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/schema_skew_m12/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/upgrade_rules/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/serve_and_dolt_server/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/server_open/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/server_session/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/proxied_server/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/terminal_styles/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/lease_line/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/partial_id_prefix/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/diagnostics/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/identifiers/compile.hxml) &&
			(cd "$repository_root" && "$repository_root/node_modules/.bin/haxe" test/issue_model/compile.hxml) &&
			"$repository_root/scripts/beadshx/test-domain-native.sh" &&
			"$repository_root/scripts/beadshx/test-storage-transaction-tracer.sh" &&
			"$repository_root/scripts/beadshx/test-embedded-session.sh" &&
			"$repository_root/scripts/beadshx/test-export-read.sh" &&
			"$repository_root/scripts/beadshx/test-sql-error-contracts.sh" &&
			"$repository_root/scripts/beadshx/test-sql-error-contracts.sh" --scalar-labels &&
			"$repository_root/scripts/beadshx/test-sql-error-contracts.sh" --embedded-comments &&
			"$repository_root/scripts/beadshx/test-sql-error-contracts.sh" --workspace-discovery &&
			"$repository_root/scripts/beadshx/test-storage-relation-tracer.sh" "${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-snapshot.sh" "${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-toolchain-schema-pin.sh" "${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/check-compatibility-manifest.sh" &&
			"$repository_root/scripts/beadshx/test-command-registry.sh" "${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-logical-state.sh" &&
			"$repository_root/scripts/beadshx/test-parity-bundle.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-parity-hygiene.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-note.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-lifecycle-ops.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-quick-todo.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-export.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-import.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-hooks-run.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-hooks-install.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-init.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-backup.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-restore-reset.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-prime-context-rules.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-delete-hierarchy.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-rename-duplicates.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-maintenance.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-doctor.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-doctor-slice2.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-dolt-remote.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-sync.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-vc-commands.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-conflicts.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-merge-slot-autopush.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-migrate.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-upgrade.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			"$repository_root/scripts/beadshx/test-serve-transport.sh" \
				"${BEADSHX_ORACLE_BIN:-$repository_root/build/bin/bd-upstream}" \
				"${BEADSHX_CANDIDATE_BIN:-$repository_root/build/bin/bdhx}" &&
			(cd "$repository_root" && {
				test_packages=(./scripts/beadshx/output-normalizers)
				if [[ -n "$(find "$repository_root/internal/beadshx" -type f -name '*.go' 2>/dev/null)" ]]; then
					test_packages=(./internal/beadshx/... "${test_packages[@]}")
				fi
				go test -tags gms_pure_go "${test_packages[@]}"
			}) &&
			(cd "$repository_root/generated/go" && go test -mod=readonly -tags gms_pure_go ./bdhx)
		;;
	generated) "$repository_root/scripts/beadshx/test-generated-governance.sh" ;;
	identity) "$repository_root/scripts/beadshx/test-release-identity.sh" ;;
	caf-intent) "$repository_root/scripts/beadshx/test-caf-provider-intent.sh" ;;
	parity)
		{ [[ -x "$repository_root/build/bin/bdhx" ]] || "$repository_root/scripts/beadshx/generate-bootstrap.sh"; } &&
			{ [[ -x "$repository_root/build/bin/bd-upstream" && -f "$repository_root/build/bin/bd-upstream.manifest.json" ]] ||
				"$repository_root/scripts/beadshx/build-upstream-oracle.sh"; } &&
		"$repository_root/scripts/beadshx/test-parity-smoke.sh"
		;;
	test)
		"$repository_root/scripts/beadshx/check-bootstrap.sh" &&
			"$repository_root/scripts/beadshx/build-upstream-oracle.sh" &&
		"$repository_root/scripts/beadshx/test-parity-smoke.sh"
		;;
	ci-local) "$repository_root/scripts/beadshx/ci-local.sh" ;;
	format)
		goroot="$(go env GOROOT)" &&
		PATH="$repository_root/node_modules/.bin:$PATH" \
			"$repository_root/node_modules/.bin/lix" run formatter \
			-s "$repository_root/src/beadshx" &&
		while IFS= read -r -d '' go_file; do
			"$goroot/bin/gofmt" -w "$go_file"
		done < <(find "$repository_root/native/go" \
			-type f -name '*.go' -print0 2>/dev/null)
		;;
	lint)
		bash -n "$repository_root"/scripts/beadshx/*.sh &&
			"$repository_root/scripts/beadshx/check-haxe-format.sh" &&
			"$repository_root/scripts/beadshx/check-bootstrap.sh"
		;;
	package)
		"$repository_root/scripts/beadshx/package-bootstrap.sh"
		;;
	clean) "$repository_root/scripts/beadshx/clean-generated.sh" ;;
	*) usage; return 2 ;;
	esac
}

mkdir -p "$log_root"
log="$log_root/$command_name.log"
if run_command >"$log" 2>&1; then
	status=pass
	exit_code=0
else
	exit_code=$?
	status=fail
fi

jq -cn \
	--arg command "$command_name" \
	--arg status "$status" \
	--arg log "build/evidence/commands/$command_name.log" \
	--argjson exitCode "$exit_code" \
	'{schemaVersion:1, command:$command, status:$status, exitCode:$exitCode, log:$log}'
exit "$exit_code"
