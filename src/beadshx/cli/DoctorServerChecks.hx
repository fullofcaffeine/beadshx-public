package beadshx.cli;

import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorServerView.DeepValidationResult;
import beadshx.cli.DoctorServerView.DoctorDiagnosticResult;
import beadshx.cli.DoctorServerView.ServerHealthResult;
import beadshx.cli.DoctorServerView.ValidateCheckEntry;
import beadshx.cli.Invocation.DoctorInvocation;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.database.sql.DB;
import beadshx.nativeextern.database.sql.NullInt64;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.database.sql.SqlPkg;
import beadshx.nativeextern.database.sql.Tx;
import beadshx.nativeextern.database.sql.TxOptions;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.mysql.Config;
import beadshx.nativeextern.mysql.MysqlPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.ServerOpen;
import beadshx.store.ServerOpenRules.DEFAULT_DATABASE;
import beadshx.store.ServerOpenRules.DEFAULT_SERVER_USER;
import beadshx.store.ServerOpenRules.parseCredentialsPassword;
import beadshx.store.ServerOpenRules.resolveServerHost;
import beadshx.store.ServerProbe;
import beadshx.store.ServerSession;
import beadshx.store.ServerSessionRules.mysqlTlsConfig;
import beadshx.store.SqlCustomConfigReader;
import beadshx.store.SqlCycleReader;
import beadshx.store.StoreResult;
import beadshx.workspace.WorkspaceConfigFile.doltBackend;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;

/**
	Confined `@:goNative` server-mode diagnostic checks for `bd doctor` Slice 2
	(`beadshx-m12-07`):
	- `--server` 6-check sequence (`cmd/bd/doctor/server.go`): Server Reachable,
	  Dolt Version, Database Exists, Schema Compatible, Connection Pool, Stale Databases.
	- `--check=validate` 5 data-integrity checks (`cmd/bd/doctor_validate.go`,
	  `cross_table.go`, `validation.go`).
	- `--deep` 5 graph integrity checks (`cmd/bd/doctor/deep.go`).
	- Full server-mode `bd doctor` shared-store runner + `--output` file export
	  + platform metadata + `doctor.suppress.<slug>` filtering (`cmd/bd/doctor.go`).
	- `--check-health` server-mode version/hint lookup (`cmd/bd/doctor_health.go`).

	Why: uses only existing read-only `ServerSession`, `ServerProbe`, `MysqlPkg`,
	and `SqlPkg` externs with ZERO new `EmbeddedWritePort` methods.
**/
@:goNative
final class DoctorServerChecks {
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static inline final MODE_0600 = 0x180;

	static inline final WAITS_FOR_GATE_SQL = "("
		+ "(EXISTS (SELECT 1 FROM dependencies cd JOIN issues child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status <> 'closed' AND child.status <> 'pinned') "
		+ "OR EXISTS (SELECT 1 FROM wisp_dependencies cd JOIN wisps child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status <> 'closed' AND child.status <> 'pinned')) "
		+ "AND NOT (COALESCE(JSON_UNQUOTE(JSON_EXTRACT(d.metadata, '$.gate')), 'all-children') = 'any-children' "
		+ "AND (EXISTS (SELECT 1 FROM dependencies cd JOIN issues child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status = 'closed') "
		+ "OR EXISTS (SELECT 1 FROM wisp_dependencies cd JOIN wisps child ON child.id = cd.issue_id "
		+ "WHERE cd.type = 'parent-child' "
		+ "AND ((d.depends_on_issue_id IS NOT NULL AND cd.depends_on_issue_id = d.depends_on_issue_id) "
		+ "OR (d.depends_on_wisp_id IS NOT NULL AND cd.depends_on_wisp_id = d.depends_on_wisp_id)) "
		+ "AND child.status = 'closed')))) "
		+ "OR (COALESCE(JSON_UNQUOTE(JSON_EXTRACT(d.metadata, '$.also_blocks')), 'false') = 'true' "
		+ "AND (EXISTS (SELECT 1 FROM issues sp WHERE sp.id = d.depends_on_issue_id AND sp.status <> 'closed' AND sp.status <> 'pinned') "
		+ "OR EXISTS (SELECT 1 FROM wisps sp WHERE sp.id = d.depends_on_wisp_id AND sp.status <> 'closed' AND sp.status <> 'pinned')))";

	/**
		Runs the exact 6-check Dolt server health suite matching
		`doctor.RunServerHealthChecks` (`cmd/bd/doctor/server.go:27-156`).

		Checks:
		1. Server Reachable (`ProbeSQLServer` TCP probe)
		2. Dolt Version (`SELECT dolt_version()`)
		3. Database Exists (`SHOW DATABASES` + targeted access check)
		4. Schema Compatible (`SELECT COUNT(*) FROM issues` + `local_metadata.bd_version`)
		5. Connection Pool (`db.Stats()`)
		6. Stale Databases (`SHOW DATABASES` against stale test/worker prefixes)

		@param absPath Absolute target workspace path.
		@return `ServerHealthResult` with check list and `overallOk`.
	**/
	public static function runServerHealthChecks(absPath:String):ServerHealthResult {
		final checks = new Array<DoctorCheck>();
		var overallOk = true;
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);

		final fields:Map<String, String> = switch readMetadataFields(beadsDir) {
			case MetadataAbsent:
				checks.push({
					name: "Server Config",
					status: DoctorRules.STATUS_ERROR,
					message: "No metadata.json found",
					detail: "",
					fix: "Run 'bd init' to initialize beads",
					category: DoctorServerView.CATEGORY_FEDERATION
				});
				return {checks: checks, overallOk: false};
			case MetadataFields(decoded):
				decoded;
			case MetadataFieldsLegacyOnly:
				final legacy = readLegacyConfigFields(beadsDir);
				if (legacy == null) {
					checks.push({
						name: "Server Config",
						status: DoctorRules.STATUS_ERROR,
						message: "Failed to load config",
						detail: "failed to decode legacy config.json",
						fix: "",
						category: DoctorServerView.CATEGORY_FEDERATION
					});
					return {checks: checks, overallOk: false};
				}
				legacy;
			case MetadataFieldsUndecodable(err):
				checks.push({
					name: "Server Config",
					status: DoctorRules.STATUS_ERROR,
					message: "Failed to load config",
					detail: err,
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				});
				return {checks: checks, overallOk: false};
			case MetadataFieldsUnsupported:
				checks.push({
					name: "Server Config",
					status: DoctorRules.STATUS_ERROR,
					message: "Failed to load config",
					detail: "unsupported metadata.json",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				});
				return {checks: checks, overallOk: false};
		};

		final cfg = LayeredConfig.forWorkspace(beadsDir);
		if (!doltBackend(fields)) {
			final backendName = mapField(fields, "backend");
			checks.push({
				name: "Server Config",
				status: DoctorRules.STATUS_WARNING,
				message: 'Server checks require Dolt; configured backend is ${DoctorRules.goQuotePure(backendName)}',
				detail: "Dolt server health checks do not apply to this backend",
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			});
			return {checks: checks, overallOk: false};
		}

		if (!doltServerMode(fields, cfg) && !cfg.sharedServerMode()) {
			final modeRaw = mapField(fields, "dolt_mode");
			final effectiveMode = modeRaw != "" ? modeRaw : "embedded";
			checks.push({
				name: "Server Config",
				status: DoctorRules.STATUS_OK,
				message: 'Dolt mode is \'${effectiveMode}\' (embedded is the default)',
				detail: "Server health checks only apply when dolt_mode is explicitly set to 'server'",
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			});
			return {checks: checks, overallOk: true};
		}

		final host = resolveServerHost(environmentValue("BEADS_DOLT_SERVER_HOST"), mapField(fields, "dolt_server_host"), cfg.getString("dolt.host"));
		final warnings = new Array<String>();
		final portRes = ServerOpen.resolveDefaultPort(beadsDir, fields, cfg, warnings);
		final port = portRes.port;
		if (port == 0) {
			checks.push({
				name: "Server port",
				status: DoctorRules.STATUS_WARNING,
				message: "No Dolt server port configured and no server running. Run any bd command to auto-start.",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			});
			return {checks: checks, overallOk: true};
		}

		// Check 1: Server Reachable
		final addr = NetPkg.joinHostPort(host, Std.string(port));
		final reachCheck = checkServerReachable(addr);
		checks.push(reachCheck);
		if (reachCheck.status == DoctorRules.STATUS_ERROR)
			return {checks: checks, overallOk: false};

		// Resolve user, password, TLS, database
		var user = environmentValue("BEADS_DOLT_SERVER_USER");
		if (user == "")
			user = mapField(fields, "dolt_server_user");
		if (user == "")
			user = DEFAULT_SERVER_USER;
		var password = environmentValue("BEADS_DOLT_PASSWORD");
		if (password == "")
			password = readCredentialsPasswordForHostPort(host, port);
		final tlsEnv = environmentValue("BEADS_DOLT_SERVER_TLS");
		final tls = tlsEnv != "" ? (tlsEnv == "1" || tlsEnv.toLowerCase() == "true") : mapField(fields, "dolt_server_tls") == "true";
		var database = environmentValue("BEADS_DOLT_SERVER_DATABASE");
		if (database == "")
			database = mapField(fields, "dolt_database");
		if (database == "")
			database = DEFAULT_DATABASE;

		// Check 2: Dolt Version (connect without selecting a database)
		final rootOpened = openRawMysqlDB(host, port, user, password, "", tls);
		if (rootOpened.db == null) {
			checks.push({
				name: "Dolt Version",
				status: DoctorRules.STATUS_ERROR,
				message: "Failed to open connection",
				detail: rootOpened.error != null ? rootOpened.error : "unknown error",
				fix: "Check MySQL driver and connection settings",
				category: DoctorServerView.CATEGORY_FEDERATION
			});
			return {checks: checks, overallOk: false};
		}
		final rootDb = rootOpened.db;
		final versionCheck = checkDoltVersion(rootDb);
		checks.push(versionCheck);
		if (versionCheck.status == DoctorRules.STATUS_ERROR) {
			rootDb.close();
			return {checks: checks, overallOk: false};
		}

		// Check 3: Database Exists
		final dbExistsRes = checkDatabaseExists(rootDb, host, port, user, password, database, tls);
		checks.push(dbExistsRes.check);
		if (dbExistsRes.check.status == DoctorRules.STATUS_ERROR)
			overallOk = false;

		// Check 4: Schema Compatible
		final targetDb = dbExistsRes.targetDb;
		final schemaCheck:DoctorCheck = targetDb != null ? checkSchemaCompatible(targetDb) : {
			name: "Schema Compatible",
			status: DoctorRules.STATUS_ERROR,
			message: "Cannot query issues table",
			detail: 'Database \'${database}\' is not accessible',
			fix: "",
			category: DoctorServerView.CATEGORY_FEDERATION
		};
		checks.push(schemaCheck);
		if (schemaCheck.status == DoctorRules.STATUS_ERROR)
			overallOk = false;

		// Check 5: Connection Pool
		final poolCheck = checkConnectionPool(targetDb != null ? targetDb : rootDb);
		checks.push(poolCheck);
		if (poolCheck.status == DoctorRules.STATUS_ERROR)
			overallOk = false;

		// Check 6: Stale Databases
		final staleCheck = checkStaleDatabases(rootDb);
		checks.push(staleCheck);
		if (staleCheck.status == DoctorRules.STATUS_ERROR)
			overallOk = false;

		if (targetDb != null)
			targetDb.close();
		rootDb.close();
		return {checks: checks, overallOk: overallOk};
	}

	/**
		Runs the 5 data-integrity checks for `bd doctor --check=validate`
		(`collectValidateChecks`, `cmd/bd/doctor_validate.go:82-90`):
		1. Cross-Table Duplicates (`fixable: true`)
		2. Duplicate Issues
		3. Orphaned Dependencies (`fixable: true`)
		4. Test Pollution
		5. Git Conflicts (`dolt_conflicts`)

		@param absPath Absolute target workspace path.
		@param orchestrator Whether `--orchestrator` duplicate tolerance is enabled.
		@param orchestratorThreshold Duplicate threshold in orchestrator mode.
		@return Ordered 5-element validate check list.
	**/
	public static function collectValidateChecks(absPath:String, orchestrator:Bool, orchestratorThreshold:Int):Array<ValidateCheckEntry> {
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		return switch ServerSession.open(beadsDir, false) {
			case ServerSessionUnavailable(_, _):
				[
					{
						check: {
							name: "Cross-Table Duplicates",
							status: DoctorRules.STATUS_OK,
							message: "N/A (no database or wisps table absent)",
							detail: "",
							fix: "",
							category: ""
						},
						fixable: true
					},
					{
						check: {
							name: "Duplicate Issues",
							status: DoctorRules.STATUS_OK,
							message: "N/A (no database)",
							detail: "",
							fix: "",
							category: ""
						},
						fixable: false
					},
					{
						check: {
							name: "Orphaned Dependencies",
							status: DoctorRules.STATUS_OK,
							message: "N/A (no database)",
							detail: "",
							fix: "",
							category: ""
						},
						fixable: true
					},
					{
						check: {
							name: "Test Pollution",
							status: DoctorRules.STATUS_OK,
							message: "N/A (no database)",
							detail: "",
							fix: "",
							category: ""
						},
						fixable: false
					},
					{
						check: {
							name: "Git Conflicts",
							status: DoctorRules.STATUS_OK,
							message: "N/A (unable to open database)",
							detail: "",
							fix: "",
							category: ""
						},
						fixable: false
					}
				];
			case ServerSessionOpened(session, _):
				final entries:Array<ValidateCheckEntry> = switch session.read(ContextPkg.background(), (ctx, tx) -> [
					{check: checkCrossTableDuplicatesTx(ctx, tx), fixable: true},
					{check: checkDuplicateIssuesTx(ctx, tx, orchestrator, orchestratorThreshold), fixable: false},
					{check: checkOrphanedDependenciesTx(ctx, tx), fixable: true},
					{check: checkTestPollutionTx(ctx, tx), fixable: false},
					{check: checkDoltConflictsTx(ctx, tx), fixable: false}
				]) {
					case ServerReadFinished(list, _): list;
					case ServerReadNotStarted(msg, _): [
							{
								check: {
									name: "Cross-Table Duplicates",
									status: DoctorRules.STATUS_WARNING,
									message: "Unable to query database",
									detail: msg,
									fix: "",
									category: ""
								},
								fixable: true
							}
						];
				};
				session.close();
				entries;
		};
	}

	/**
		Runs full graph-integrity validation for `bd doctor --deep` matching
		`doctor.RunDeepValidation` (`cmd/bd/doctor/deep.go:29-123`):
		1. Parent Consistency
		2. Dependency Integrity
		3. Epic Completeness (advisory warning, does not fail `overallOk`)
		4. Mail Thread Integrity
		5. Molecule Integrity

		@param absPath Absolute target workspace path.
		@return Completed `DeepValidationResult`.
	**/
	public static function runDeepValidation(absPath:String):DeepValidationResult {
		final emptyCheck:DoctorCheck = {
			name: "",
			status: "",
			message: "",
			detail: "",
			fix: "",
			category: ""
		};
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		final backendOk = switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): doltBackend(fields);
			case _: true;
		};
		if (!backendOk) {
			final backendName = switch readMetadataFields(beadsDir) {
				case MetadataFields(fields): mapField(fields, "backend");
				case _: "unknown";
			};
			final check:DoctorCheck = {
				name: "Deep Validation",
				status: DoctorRules.STATUS_WARNING,
				message: 'N/A (deep validation requires Dolt; configured backend is ${DoctorRules.goQuotePure(backendName)})',
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_MAINTENANCE
			};
			return {
				parentConsistency: emptyCheck,
				dependencyIntegrity: emptyCheck,
				epicCompleteness: emptyCheck,
				mailThreadIntegrity: emptyCheck,
				moleculeIntegrity: emptyCheck,
				allChecks: [check],
				totalIssues: 0,
				totalDependencies: 0,
				overallOk: true
			};
		}

		return switch ServerSession.open(beadsDir, false) {
			case ServerSessionUnavailable(message, _):
				final check:DoctorCheck = {
					name: "Deep Validation",
					status: DoctorRules.STATUS_ERROR,
					message: "Unable to open database",
					detail: message,
					fix: "",
					category: DoctorServerView.CATEGORY_MAINTENANCE
				};
				{
					parentConsistency: emptyCheck,
					dependencyIntegrity: emptyCheck,
					epicCompleteness: emptyCheck,
					mailThreadIntegrity: emptyCheck,
					moleculeIntegrity: emptyCheck,
					allChecks: [check],
					totalIssues: 0,
					totalDependencies: 0,
					overallOk: false
				};
			case ServerSessionOpened(session, _):
				final outcome:DeepValidationResult = switch session.read(ContextPkg.background(), (ctx, tx) -> {
					final totalIssues = querySingleIntOrZero(ctx, tx, "SELECT COUNT(*) FROM issues");
					final totalDeps = querySingleIntOrZero(ctx, tx, "SELECT COUNT(*) FROM dependencies")
						+ querySingleIntOrZero(ctx, tx, "SELECT COUNT(*) FROM wisp_dependencies");
					final parent = checkParentConsistencyTx(ctx, tx);
					final depInt = checkDependencyIntegrityTx(ctx, tx);
					final epic = checkEpicCompletenessTx(ctx, tx);
					final mail = checkMailThreadIntegrityTx(ctx, tx);
					final mol = checkMoleculeIntegrityTx(ctx, tx);
					final overallOk = parent.status != DoctorRules.STATUS_ERROR
						&& depInt.status != DoctorRules.STATUS_ERROR
						&& mail.status != DoctorRules.STATUS_ERROR
						&& mol.status != DoctorRules.STATUS_ERROR;
					final deepResult:DeepValidationResult = {
						parentConsistency: parent,
						dependencyIntegrity: depInt,
						epicCompleteness: epic,
						mailThreadIntegrity: mail,
						moleculeIntegrity: mol,
						allChecks: [parent, depInt, epic, mail, mol],
						totalIssues: totalIssues,
						totalDependencies: totalDeps,
						overallOk: overallOk
					};
					return deepResult;
				}) {
					case ServerReadFinished(res, _): res;
					case ServerReadNotStarted(msg, _):
						final errCheck:DoctorCheck = {
							name: "Deep Validation",
							status: DoctorRules.STATUS_ERROR,
							message: "Unable to open database",
							detail: msg,
							fix: "",
							category: DoctorServerView.CATEGORY_MAINTENANCE
						};
						{
							parentConsistency: emptyCheck,
							dependencyIntegrity: emptyCheck,
							epicCompleteness: emptyCheck,
							mailThreadIntegrity: emptyCheck,
							moleculeIntegrity: emptyCheck,
							allChecks: [errCheck],
							totalIssues: 0,
							totalDependencies: 0,
							overallOk: false
						};
				};
				session.close();
				outcome;
		};
	}

	/**
		Runs the full server-mode `bd doctor` shared-store diagnostic pass
		(`runDiagnostics`, `cmd/bd/doctor.go:440-1004`), applying
		`doctor.suppress.<slug>` warning filters before returning.

		@param absPath Absolute target workspace path.
		@param req Parsed `bd doctor` invocation flags.
		@param skipNetwork Whether network update checks are disabled (`--json` or non-TTY).
		@return Complete `DoctorDiagnosticResult`.
	**/
	public static function runFullDiagnostics(absPath:String, req:DoctorInvocation, skipNetwork:Bool):DoctorDiagnosticResult {
		final cliVersion = InfoChanges.currentVersion;
		final checks = new Array<DoctorCheck>();
		var overallOk = true;
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);

		var orchestrator = req.orchestrator;
		if (!orchestrator && OsPkg.stat(FilepathPkg.join(beadsDir, "routes.jsonl")).value2 == null)
			orchestrator = true;

		// 1. Installation (.beads/ directory)
		final installCheck = checkInstallation(absPath, beadsDir);
		checks.push(installCheck);
		if (installCheck.status != DoctorRules.STATUS_OK)
			overallOk = false;

		// 2. Git Hooks
		final hooksCheck = checkGitHooksSummary(absPath, cliVersion);
		checks.push(hooksCheck);

		if (installCheck.status != DoctorRules.STATUS_OK) {
			return {
				path: absPath,
				checks: checks,
				overallOk: overallOk,
				cliVersion: cliVersion,
				timestamp: "",
				platform: null,
				suppressedCount: 0
			};
		}

		// 3. Metadata Config (GH#2478)
		final metaPath = FilepathPkg.join(beadsDir, "metadata.json");
		if (OsPkg.stat(metaPath).value2 != null) {
			checks.push({
				name: "Metadata Config",
				status: DoctorRules.STATUS_ERROR,
				message: "metadata.json is missing",
				detail: "",
				fix: "Run 'bd doctor --fix' to regenerate with defaults, or 'bd init --force'",
				category: DoctorServerView.CATEGORY_CORE
			});
			overallOk = false;
		} else {
			checks.push({
				name: "Metadata Config",
				status: DoctorRules.STATUS_OK,
				message: "metadata.json present",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_CORE
			});
		}

		// 4. Shared ServerSession for all DB-backed checks (GH#2636)
		final suppressed = new Map<String, Bool>();
		switch ServerSession.open(beadsDir, false) {
			case ServerSessionUnavailable(openErr, _):
				checks.push({
					name: "Database",
					status: DoctorRules.STATUS_ERROR,
					message: "Unable to open database",
					detail: 'Storage: Dolt\n\nError: ${openErr}',
					fix: "Check 'bd dolt status' for server availability and configured database name, then re-run 'bd doctor'",
					category: DoctorServerView.CATEGORY_CORE
				});
				overallOk = false;
				checks.push({
					name: "Schema Compatibility",
					status: DoctorRules.STATUS_OK,
					message: "N/A (no database)",
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_CORE
				});
				checks.push({
					name: "Database Integrity",
					status: DoctorRules.STATUS_OK,
					message: "N/A (no database)",
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_CORE
				});
				checks.push({
					name: "Dolt Connection",
					status: DoctorRules.STATUS_ERROR,
					message: "Failed to connect to Dolt server",
					detail: openErr,
					fix: "Ensure dolt sql-server is running, or check server host/port configuration",
					category: DoctorServerView.CATEGORY_CORE
				});
				checks.push(checkPermissions(beadsDir, false));
			case ServerSessionOpened(session, resolved):
				final readRes = session.read(ContextPkg.background(), (ctx, tx) -> {
					final dbVer = checkDatabaseVersionTx(ctx, tx, cliVersion);
					final schema = checkSchemaCompatTx(ctx, tx);
					final integrity = checkDatabaseIntegrityTx(ctx, tx);
					final doltConn:DoctorCheck = {
						name: "Dolt Connection",
						status: DoctorRules.STATUS_OK,
						message: "Connected successfully",
						detail: 'Storage: Dolt (server ${resolved.host}:${resolved.port})',
						fix: "",
						category: DoctorServerView.CATEGORY_CORE
					};
					final doltCount = querySingleIntOrZero(ctx, tx, "SELECT COUNT(*) FROM issues");
					final doltIssues:DoctorCheck = {
						name: "Dolt Issue Count",
						status: DoctorRules.STATUS_OK,
						message: '${doltCount} issue(s)',
						detail: "",
						fix: "",
						category: DoctorServerView.CATEGORY_DATA
					};
					final cycles = checkDependencyCyclesTx(ctx, tx);
					final blocked = checkBlockedConsistencyTx(ctx, tx);
					final crossDup = withCategory(checkCrossTableDuplicatesTx(ctx, tx), DoctorServerView.CATEGORY_DATA);
					final orphanDeps = withCategory(checkOrphanedDependenciesTx(ctx, tx), DoctorServerView.CATEGORY_METADATA);
					final childParent = checkChildParentDependenciesTx(ctx, tx);
					final dups = withCategory(checkDuplicateIssuesTx(ctx, tx, orchestrator, req.orchestratorDuplicatesThreshold),
						DoctorServerView.CATEGORY_METADATA);
					final pollution = withCategory(checkTestPollutionTx(ctx, tx), DoctorServerView.CATEGORY_METADATA);
					final conflicts = withCategory(checkDoltConflictsTx(ctx, tx), DoctorServerView.CATEGORY_GIT);

					final configMap = new Map<String, String>();
					switch SqlCustomConfigReader.readSettings(ctx, tx) {
						case Success(settings):
							for (s in settings)
								configMap.set(s.key, s.value);
						case Failure(_):
					}
					return {
						dbChecks: [
							dbVer,
							schema,
							integrity,
							doltConn,
							doltIssues,
							cycles,
							blocked,
							crossDup,
							orphanDeps,
							childParent,
							dups,
							pollution,
							conflicts
						],
						configMap: configMap
					};
				});
				session.close();

				switch readRes {
					case ServerReadFinished(bundle, _):
						for (c in bundle.dbChecks) {
							checks.push(c);
							if (c.status == DoctorRules.STATUS_ERROR
								|| (c.name == "Dependency Cycles" && c.status == DoctorRules.STATUS_WARNING))
								overallOk = false;
						}
						final parsedSupp = DoctorFixRules.extractSuppressedSlugs(bundle.configMap);
						for (k => v in parsedSupp)
							suppressed.set(k, v);
						final perm = checkPermissions(beadsDir, true);
						checks.push(perm);
						if (perm.status == DoctorRules.STATUS_ERROR) overallOk = false;
					case ServerReadNotStarted(errMsg, _):
						checks.push({
							name: "Database",
							status: DoctorRules.STATUS_ERROR,
							message: "Unable to read database",
							detail: errMsg,
							fix: "Check 'bd dolt status' for server availability",
							category: DoctorServerView.CATEGORY_CORE
						});
						overallOk = false;
				}
		}

		// 5. CLI Version (local-only in deterministic/non-interactive contexts)
		checks.push({
			name: "CLI Version",
			status: DoctorRules.STATUS_OK,
			message: skipNetwork ? '${cliVersion} (local check only)' : cliVersion,
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_CORE
		});

		// 6. Lock Files
		final lockCheck = checkStaleLockFiles(beadsDir);
		checks.push(lockCheck);
		if (lockCheck.status == DoctorRules.STATUS_WARNING || lockCheck.status == DoctorRules.STATUS_ERROR)
			overallOk = false;

		// 7. Gitignore & Project Gitignore & Redirect/Last-Touched Tracking
		checks.push(checkBeadsGitignore(beadsDir));
		checks.push(checkProjectGitignore(absPath));
		checks.push(checkGitUntrackedRuntimeFile(absPath, FilepathPkg.join(absPath, ".beads", "redirect"), "Redirect Tracking", "redirect"));
		checks.push(checkGitUntrackedRuntimeFile(absPath, FilepathPkg.join(absPath, ".beads", "last-touched"), "Last-Touched Tracking", "last-touched"));

		// 8. Classic Artifacts summary
		checks.push(checkClassicArtifactsSummary(absPath));

		// 9. GH#1095 warning suppression (`doctor.suppress.<slug> = true`)
		final filtered = DoctorFixRules.applySuppressedWarnings(checks, suppressed, overallOk);
		return {
			path: absPath,
			checks: filtered.checks,
			overallOk: filtered.overallOk,
			cliVersion: cliVersion,
			timestamp: "",
			platform: null,
			suppressedCount: filtered.suppressedCount
		};
	}

	/**
		Collects platform metadata for `--output` and `--json` diagnostics
		(`doctor.CollectPlatformInfo`, `cmd/bd/doctor/perf.go:27-40`).

		@param absPath Absolute target workspace path.
		@return Map containing `os_arch` and `backend`.
	**/
	public static function collectPlatformInfo(absPath:String):Map<String, String> {
		final info = new Map<String, String>();
		info.set("os_arch", DoctorRunner.platformOsArch());
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		final isDolt = switch readMetadataFields(beadsDir) {
			case MetadataFields(fields): doltBackend(fields);
			case _: true;
		};
		info.set("backend", isDolt ? "dolt" : "unknown");
		return info;
	}

	/**
		Writes rendered JSON diagnostics to `outputPath` for `--output`
		(`exportDiagnostics`, `cmd/bd/doctor.go:1098-1113`).

		@param outputPath Destination file path.
		@param content Rendered JSON text.
		@return `Success(true)` on write success, or `Failure` on I/O error.
	**/
	public static function exportDiagnosticsFile(outputPath:String, content:String):StoreResult<Bool> {
		final symErr = InitRunner.refuseSymlink(outputPath);
		if (symErr != null)
			return Failure('failed to create output file: ${symErr}');
		return switch AtomicFileWriter.writeString(outputPath, content, MODE_0600) {
			case AtomicWritten: Success(true);
			case AtomicCreateFailed(msg): Failure('failed to create output file: ${msg}');
			case AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): Failure('failed to write JSON: ${msg}');
		};
	}

	/**
		Optional fast server probe for `bd doctor --check-health` in server mode
		(`cmd/bd/doctor_health.go:36-68`): checks `hints.doctor == false` and
		`local_metadata.bd_version` mismatch without ever failing on unreachable server.

		@param beadsDir Resolved `.beads` directory.
		@param cliVersion Current CLI version string.
		@return Suppression flag and optional version mismatch issue line.
	**/
	public static function checkHealthServerExtras(beadsDir:String, cliVersion:String):{suppressed:Bool, versionIssue:String} {
		return switch ServerSession.open(beadsDir, false) {
			case ServerSessionUnavailable(_, _):
				{suppressed: false, versionIssue: ""};
			case ServerSessionOpened(session, _):
				final res = switch session.read(ContextPkg.background(), (ctx, tx) -> {
					var suppressed = false;
					switch SqlCustomConfigReader.readSetting(ctx, tx, DoctorRules.CONFIG_KEY_HINTS_DOCTOR) {
						case Success(val):
							if (val.toLowerCase() == "false") suppressed = true;
						case Failure(_):
					}
					var versionIssue = "";
					if (!suppressed) {
						switch SqlCustomConfigReader.readLocalMetadata(ctx, tx, "bd_version") {
							case Success(dbVer):
								if (dbVer != "" && dbVer != cliVersion) versionIssue = 'Version mismatch (CLI: ${cliVersion}, database: ${dbVer})';
							case Failure(_):
						}
					}
					return {suppressed: suppressed, versionIssue: versionIssue};
				}) {
					case ServerReadFinished(v, _): v;
					case ServerReadNotStarted(_, _): {suppressed: false, versionIssue: ""};
				};
				session.close();
				res;
		};
	}

	// --- Server Health Check Helpers (`cmd/bd/doctor/server.go`) ---

	static function checkServerReachable(addr:String):DoctorCheck {
		final timeout = TimePkg.parseDuration("5s").value1;
		return switch ServerProbe.probeSqlServer("tcp", addr, timeout) {
			case ProbeReachable(_):
				{
					name: "Server Reachable",
					status: DoctorRules.STATUS_OK,
					message: 'Connected to ${addr}',
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				};
			case ProbeUnreachable(errText):
				{
					name: "Server Reachable",
					status: DoctorRules.STATUS_ERROR,
					message: 'Cannot connect to ${addr}',
					detail: errText,
					fix: "Ensure dolt sql-server is running and accessible",
					category: DoctorServerView.CATEGORY_FEDERATION
				};
		};
	}

	static function openRawMysqlDB(host:String, port:Int, user:String, password:String, database:String, tls:Bool):{db:Null<DB>, error:Null<String>} {
		final cfg:Config = MysqlPkg.newConfig();
		cfg.user = user;
		cfg.passwd = password;
		cfg.net = "tcp";
		cfg.addr = NetPkg.joinHostPort(host, Std.string(port));
		cfg.dbName = database;
		cfg.parseTime = true;
		cfg.interpolateParams = true;
		cfg.allowNativePasswords = true;
		cfg.tlsConfig = mysqlTlsConfig(tls);
		cfg.timeout = TimePkg.parseDuration("5s").value1;
		final connRes = MysqlPkg.newConnector(cfg);
		if (connRes.value2 != null)
			return {db: null, error: connRes.value2.text()};
		final db = SqlPkg.openDB(connRes.value1);
		db.setMaxOpenConns(2);
		db.setMaxIdleConns(1);
		db.setConnMaxLifetime(TimePkg.parseDuration("30s").value1);
		return {db: db, error: null};
	}

	static function checkDoltVersion(db:DB):DoctorCheck {
		final timed = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final pingErr = db.pingContext(timed.context);
		if (pingErr != null) {
			timed.cancel();
			return {
				name: "Dolt Version",
				status: DoctorRules.STATUS_ERROR,
				message: "Server not responding",
				detail: pingErr.message,
				fix: "Ensure dolt sql-server is running",
				category: DoctorServerView.CATEGORY_FEDERATION
			};
		}
		final begun = db.beginTx(timed.context, new TxOptions());
		if (begun.value2 != null) {
			timed.cancel();
			return {
				name: "Dolt Version",
				status: DoctorRules.STATUS_ERROR,
				message: "Failed to query version",
				detail: begun.value2.message,
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			};
		}
		final tx = begun.value1;
		final q = tx.queryNativeContext(timed.context, "SELECT dolt_version()");
		if (q.error != null) {
			final errText = q.error.text();
			tx.rollback();
			timed.cancel();
			if (errText.indexOf("Unknown") >= 0 || errText.indexOf("doesn't exist") >= 0) {
				return {
					name: "Dolt Version",
					status: DoctorRules.STATUS_ERROR,
					message: "Server is not Dolt",
					detail: "dolt_version() function not found - this may be a MySQL server, not Dolt",
					fix: "Ensure you're connecting to a Dolt sql-server, not vanilla MySQL",
					category: DoctorServerView.CATEGORY_FEDERATION
				};
			}
			return {
				name: "Dolt Version",
				status: DoctorRules.STATUS_ERROR,
				message: "Failed to query version",
				detail: errText,
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			};
		}
		final version = new NullString();
		if (q.rows.next())
			q.rows.scanNative(version);
		q.rows.closeNative();
		tx.rollback();
		timed.cancel();
		return {
			name: "Dolt Version",
			status: DoctorRules.STATUS_OK,
			message: 'Dolt ${version.valid ? version.string : ""}',
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_FEDERATION
		};
	}

	static function checkDatabaseExists(rootDb:DB, host:String, port:Int, user:String, password:String, database:String,
			tls:Bool):{check:DoctorCheck, targetDb:Null<DB>} {
		final validId = DoctorFixRules.isValidSqlIdentifier(database);
		final legacyHyphen = !validId && DoctorFixRules.isHyphenatedLegacyDbName(database);
		if (!validId && !legacyHyphen) {
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_ERROR,
					message: 'Invalid database name \'${database}\'',
					detail: "Database name must be alphanumeric with underscores only",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}

		final timed = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final begun = rootDb.beginTx(timed.context, new TxOptions());
		if (begun.value2 != null) {
			timed.cancel();
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_ERROR,
					message: "Failed to query databases",
					detail: begun.value2.message,
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}
		final tx = begun.value1;
		final q = tx.queryContext(timed.context, "SHOW DATABASES");
		if (q.value2 != null) {
			tx.rollback();
			timed.cancel();
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_ERROR,
					message: "Failed to query databases",
					detail: q.value2.toString(),
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}
		var found = false;
		while (q.value1.next()) {
			final name = new NullString();
			if (q.value1.scan(name) == null && name.valid && name.string == database) {
				found = true;
				break;
			}
		}
		final rowErr = q.value1.err();
		q.value1.close();
		tx.rollback();
		timed.cancel();
		if (rowErr != null) {
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_WARNING,
					message: "Row iteration error",
					detail: rowErr.toString(),
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}
		if (!found) {
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_ERROR,
					message: 'Database \'${database}\' not found',
					detail: "",
					fix: 'Run \'bd bootstrap\' to recover the existing \'${database}\' database safely. Use \'bd init\' only for brand-new projects.',
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}

		// Open database-selected pool to verify access cleanly without requiring USE Exec.
		final targetOpened = openRawMysqlDB(host, port, user, password, database, tls);
		if (targetOpened.db == null) {
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_ERROR,
					message: 'Cannot access database \'${database}\'',
					detail: targetOpened.error != null ? targetOpened.error : "",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}
		final pingTimed = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final targetPing = targetOpened.db.pingContext(pingTimed.context);
		pingTimed.cancel();
		if (targetPing != null) {
			targetOpened.db.close();
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_ERROR,
					message: 'Cannot access database \'${database}\'',
					detail: targetPing.message,
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: null
			};
		}

		if (database.indexOf("-") >= 0) {
			return {
				check: {
					name: "Database Exists",
					status: DoctorRules.STATUS_WARNING,
					message: 'Database \'${database}\' uses hyphens (legacy naming)',
					detail: "New projects use underscores. To migrate: export data, run 'bd init --force', re-import.",
					fix: "",
					category: DoctorServerView.CATEGORY_FEDERATION
				},
				targetDb: targetOpened.db
			};
		}

		return {
			check: {
				name: "Database Exists",
				status: DoctorRules.STATUS_OK,
				message: 'Database \'${database}\' accessible',
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			},
			targetDb: targetOpened.db
		};
	}

	static function checkSchemaCompatible(db:DB):DoctorCheck {
		final timed = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("5s").value1);
		final begun = db.beginTx(timed.context, new TxOptions());
		if (begun.value2 != null) {
			timed.cancel();
			return {
				name: "Schema Compatible",
				status: DoctorRules.STATUS_ERROR,
				message: "Cannot query issues table",
				detail: begun.value2.message,
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			};
		}
		final tx = begun.value1;
		final countQ = tx.queryNativeContext(timed.context, "SELECT COUNT(*) FROM issues");
		if (countQ.error != null) {
			final errText = countQ.error.text();
			tx.rollback();
			timed.cancel();
			if (errText.indexOf("doesn't exist") >= 0 || errText.indexOf("Unknown table") >= 0) {
				return {
					name: "Schema Compatible",
					status: DoctorRules.STATUS_ERROR,
					message: "Issues table not found",
					detail: "",
					fix: "Run 'bd init' to create schema",
					category: DoctorServerView.CATEGORY_FEDERATION
				};
			}
			return {
				name: "Schema Compatible",
				status: DoctorRules.STATUS_ERROR,
				message: "Cannot query issues table",
				detail: errText,
				fix: "",
				category: DoctorServerView.CATEGORY_FEDERATION
			};
		}
		final countPtr = go.NativePointer.of(0);
		if (countQ.rows.next())
			countQ.rows.scan(countPtr);
		countQ.rows.closeNative();
		final issueCount = countPtr.get();

		final verQ = tx.queryNativeContext(timed.context, "SELECT value FROM local_metadata WHERE `key` = 'bd_version'");
		var bdVersion = "";
		if (verQ.error != null) {
			final errText = verQ.error.text();
			if (errText.indexOf("doesn't exist") >= 0 || errText.indexOf("Unknown table") >= 0) {
				tx.rollback();
				timed.cancel();
				return {
					name: "Schema Compatible",
					status: DoctorRules.STATUS_WARNING,
					message: '${issueCount} issues found (no metadata table)',
					detail: "",
					fix: "Run 'bd migrate' to update schema",
					category: DoctorServerView.CATEGORY_FEDERATION
				};
			}
		} else {
			final verVal = new NullString();
			if (verQ.rows.next())
				verQ.rows.scanNative(verVal);
			verQ.rows.closeNative();
			if (verVal.valid)
				bdVersion = verVal.string;
		}
		tx.rollback();
		timed.cancel();
		final msg = bdVersion != "" ? '${issueCount} issues (bd ${bdVersion})' : '${issueCount} issues';
		return {
			name: "Schema Compatible",
			status: DoctorRules.STATUS_OK,
			message: msg,
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_FEDERATION
		};
	}

	static function checkConnectionPool(db:DB):DoctorCheck {
		final stats = db.stats();
		final detail = 'open: ${stats.openConnections}, in_use: ${stats.inUse}, idle: ${stats.idle}';
		return {
			name: "Connection Pool",
			status: DoctorRules.STATUS_OK,
			message: "Pool healthy",
			detail: detail,
			fix: "",
			category: DoctorServerView.CATEGORY_FEDERATION
		};
	}

	static function checkStaleDatabases(rootDb:DB):DoctorCheck {
		final timed = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("10s").value1);
		final begun = rootDb.beginTx(timed.context, new TxOptions());
		if (begun.value2 != null) {
			timed.cancel();
			return {
				name: "Stale Databases",
				status: DoctorRules.STATUS_ERROR,
				message: "Failed to list databases",
				detail: begun.value2.message,
				fix: "",
				category: DoctorServerView.CATEGORY_MAINTENANCE
			};
		}
		final tx = begun.value1;
		final q = tx.queryContext(timed.context, "SHOW DATABASES");
		if (q.value2 != null) {
			tx.rollback();
			timed.cancel();
			return {
				name: "Stale Databases",
				status: DoctorRules.STATUS_ERROR,
				message: "Failed to list databases",
				detail: q.value2.toString(),
				fix: "",
				category: DoctorServerView.CATEGORY_MAINTENANCE
			};
		}
		final stale = new Array<String>();
		var total = 0;
		while (q.value1.next()) {
			final name = new NullString();
			if (q.value1.scan(name) == null && name.valid) {
				total++;
				if (DoctorFixRules.isStaleDatabaseName(name.string))
					stale.push(name.string);
			}
		}
		final rowErr = q.value1.err();
		q.value1.close();
		tx.rollback();
		timed.cancel();
		if (rowErr != null) {
			return {
				name: "Stale Databases",
				status: DoctorRules.STATUS_WARNING,
				message: "Row iteration error",
				detail: rowErr.toString(),
				fix: "",
				category: DoctorServerView.CATEGORY_MAINTENANCE
			};
		}
		if (stale.length == 0) {
			return {
				name: "Stale Databases",
				status: DoctorRules.STATUS_OK,
				message: '${total} databases, no stale test/polecat databases found',
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_MAINTENANCE
			};
		}
		final detail = new StringBuf();
		detail.add('Found ${stale.length} stale databases (of ${total} total):\n');
		final shown = stale.length > 10 ? 10 : stale.length;
		for (i in 0...shown)
			detail.add('  ${stale[i]}\n');
		if (stale.length > 10)
			detail.add('  ... and ${stale.length - 10} more\n');
		return {
			name: "Stale Databases",
			status: DoctorRules.STATUS_WARNING,
			message: '${stale.length} stale test/polecat databases found',
			detail: goTrimSpace(detail.toString()),
			fix: "Run 'bd dolt clean-databases' to drop stale databases",
			category: DoctorServerView.CATEGORY_MAINTENANCE
		};
	}

	// --- Shared Validate & Full-Doctor SQL Checks ---

	static function dependencyUnionSql():String {
		return 'SELECT \'dependencies\' AS dep_table, issue_id, ${DEP_TARGET_EXPR} AS depends_on_id, type FROM dependencies '
			+ 'UNION ALL '
			+ 'SELECT \'wisp_dependencies\' AS dep_table, issue_id, ${DEP_TARGET_EXPR} AS depends_on_id, type FROM wisp_dependencies';
	}

	static function dependencyUnionWithThreadSql():String {
		return 'SELECT \'dependencies\' AS dep_table, issue_id, ${DEP_TARGET_EXPR} AS depends_on_id, type, thread_id FROM dependencies '
			+ 'UNION ALL '
			+ 'SELECT \'wisp_dependencies\' AS dep_table, issue_id, ${DEP_TARGET_EXPR} AS depends_on_id, type, thread_id FROM wisp_dependencies';
	}

	static function checkCrossTableDuplicatesTx(ctx:Context, tx:Tx):DoctorCheck {
		final q = tx.queryNativeContext(ctx, "SELECT COUNT(*) FROM issues WHERE id IN (SELECT id FROM wisps)");
		if (q.error != null) {
			return {
				name: "Cross-Table Duplicates",
				status: DoctorRules.STATUS_OK,
				message: "N/A (no database or wisps table absent)",
				detail: "",
				fix: "",
				category: ""
			};
		}
		final countPtr = go.NativePointer.of(0);
		if (q.rows.next())
			q.rows.scan(countPtr);
		q.rows.closeNative();
		final count = countPtr.get();
		if (count == 0) {
			return {
				name: "Cross-Table Duplicates",
				status: DoctorRules.STATUS_OK,
				message: "No cross-table duplicates",
				detail: "",
				fix: "",
				category: ""
			};
		}
		return {
			name: "Cross-Table Duplicates",
			status: DoctorRules.STATUS_ERROR,
			message: '${count} id(s) exist in both issues and wisps',
			detail: "Stale issues-table copies break every lookup for the affected IDs",
			fix: "Run 'bd doctor --check=validate --fix' to remove stale issues copies (wisps are canonical)",
			category: ""
		};
	}

	static function checkDuplicateIssuesTx(ctx:Context, tx:Tx, orchestrator:Bool, orchestratorThreshold:Int):DoctorCheck {
		final sql = "SELECT COUNT(*) as group_count, SUM(cnt - 1) as dup_count FROM ("
			+ "SELECT COUNT(*) as cnt FROM issues WHERE status != 'closed' "
			+ "GROUP BY title, description, design, acceptance_criteria, status HAVING COUNT(*) > 1"
			+ ") dups";
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Duplicate Issues",
				status: DoctorRules.STATUS_WARNING,
				message: "N/A (unable to query issues)",
				detail: "",
				fix: "",
				category: ""
			};
		}
		final groupCount = new NullInt64();
		final dupCount = new NullInt64();
		if (q.rows.next())
			q.rows.scanNative(groupCount, dupCount);
		q.rows.closeNative();
		final duplicateGroups = nullInt64ToInt(groupCount);
		final totalDuplicates = nullInt64ToInt(dupCount);
		final threshold = orchestrator ? orchestratorThreshold : 0;
		if (totalDuplicates == 0) {
			return {
				name: "Duplicate Issues",
				status: DoctorRules.STATUS_OK,
				message: "No duplicate issues",
				detail: "",
				fix: "",
				category: ""
			};
		}
		if (totalDuplicates > threshold) {
			return {
				name: "Duplicate Issues",
				status: DoctorRules.STATUS_WARNING,
				message: '${totalDuplicates} duplicate issue(s) in ${duplicateGroups} group(s)',
				detail: "Duplicates cannot be auto-fixed",
				fix: "Run 'bd duplicates' to review and merge duplicates",
				category: ""
			};
		}
		final msg = orchestrator ? '${totalDuplicates} duplicate(s) detected (within orchestrator threshold of ${threshold})' : "No duplicate issues";
		return {
			name: "Duplicate Issues",
			status: DoctorRules.STATUS_OK,
			message: msg,
			detail: "",
			fix: "",
			category: ""
		};
	}

	static function checkOrphanedDependenciesTx(ctx:Context, tx:Tx):DoctorCheck {
		final sql = 'SELECT d.issue_id, d.depends_on_id, d.type FROM (${dependencyUnionSql()}) d '
			+ 'WHERE d.depends_on_id NOT LIKE \'external:%\' '
			+ 'AND NOT EXISTS (SELECT 1 FROM issues i WHERE i.id = d.depends_on_id) '
			+ 'AND NOT EXISTS (SELECT 1 FROM wisps w WHERE w.id = d.depends_on_id)';
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Orphaned Dependencies",
				status: DoctorRules.STATUS_WARNING,
				message: "N/A (query failed)",
				detail: "",
				fix: "",
				category: ""
			};
		}
		final orphans = new Array<String>();
		while (q.rows.next()) {
			final iid = go.NativePointer.of("");
			final did = go.NativePointer.of("");
			final dt = go.NativePointer.of("");
			if (q.rows.scan(iid, did, dt) == null)
				orphans.push('${iid.get()}→${did.get()}');
		}
		final rowErr = q.rows.errNative();
		q.rows.closeNative();
		if (rowErr != null) {
			return {
				name: "Orphaned Dependencies",
				status: DoctorRules.STATUS_WARNING,
				message: "Row iteration error",
				detail: rowErr.text(),
				fix: "",
				category: ""
			};
		}
		if (orphans.length == 0) {
			return {
				name: "Orphaned Dependencies",
				status: DoctorRules.STATUS_OK,
				message: "No orphaned dependencies",
				detail: "",
				fix: "",
				category: ""
			};
		}
		var detail = orphans.join(", ");
		if (detail.length > 200)
			detail = detail.substr(0, 200) + "...";
		return {
			name: "Orphaned Dependencies",
			status: DoctorRules.STATUS_WARNING,
			message: '${orphans.length} orphaned dependency reference(s)',
			detail: detail,
			fix: "Run 'bd doctor --fix' to remove orphaned dependencies",
			category: ""
		};
	}

	static function checkChildParentDependenciesTx(ctx:Context, tx:Tx):DoctorCheck {
		final sql = 'SELECT d.issue_id, d.depends_on_id FROM (${dependencyUnionSql()}) d '
			+ 'WHERE d.issue_id LIKE CONCAT(d.depends_on_id, \'.%\') '
			+ 'AND d.type IN (\'blocks\', \'conditional-blocks\', \'waits-for\')';
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Child-Parent Dependencies",
				status: DoctorRules.STATUS_WARNING,
				message: "N/A (query failed)",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final bad = new Array<String>();
		while (q.rows.next()) {
			final iid = go.NativePointer.of("");
			final did = go.NativePointer.of("");
			if (q.rows.scan(iid, did) == null)
				bad.push('${iid.get()}→${did.get()}');
		}
		q.rows.closeNative();
		if (bad.length == 0) {
			return {
				name: "Child-Parent Dependencies",
				status: DoctorRules.STATUS_OK,
				message: "No child→parent dependencies",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		var detail = bad.join(", ");
		if (detail.length > 200)
			detail = detail.substr(0, 200) + "...";
		return {
			name: "Child-Parent Dependencies",
			status: DoctorRules.STATUS_WARNING,
			message: '${bad.length} child→parent dependency detected (may cause deadlock)',
			detail: detail,
			fix: "Run 'bd doctor --fix --fix-child-parent' to remove (if unintentional)",
			category: DoctorServerView.CATEGORY_METADATA
		};
	}

	static function checkTestPollutionTx(ctx:Context, tx:Tx):DoctorCheck {
		final sql = "SELECT COUNT(*) FROM issues WHERE ("
			+ "title LIKE 'test-%' OR title LIKE 'Test Issue%' OR title LIKE '%test issue%' OR id LIKE 'test-%'"
			+ ")";
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Test Pollution",
				status: DoctorRules.STATUS_WARNING,
				message: "N/A (query failed)",
				detail: "",
				fix: "",
				category: ""
			};
		}
		final countPtr = go.NativePointer.of(0);
		if (q.rows.next())
			q.rows.scan(countPtr);
		q.rows.closeNative();
		final count = countPtr.get();
		if (count == 0) {
			return {
				name: "Test Pollution",
				status: DoctorRules.STATUS_OK,
				message: "No test pollution detected",
				detail: "",
				fix: "",
				category: ""
			};
		}
		return {
			name: "Test Pollution",
			status: DoctorRules.STATUS_WARNING,
			message: '${count} potential test issue(s) detected',
			detail: "Test issues may have leaked into production database",
			fix: "Run 'bd doctor --check=pollution' to review and clean test issues",
			category: ""
		};
	}

	static function checkDoltConflictsTx(ctx:Context, tx:Tx):DoctorCheck {
		final q = tx.queryNativeContext(ctx, "SELECT `table`, num_conflicts FROM dolt_conflicts");
		if (q.error != null) {
			final errText = q.error.text();
			if (isTableNotExist(q.error) || errText.indexOf("no such table") >= 0 || errText.indexOf("doesn't exist") >= 0) {
				return {
					name: "Git Conflicts",
					status: DoctorRules.STATUS_OK,
					message: "No conflicts",
					detail: "",
					fix: "",
					category: ""
				};
			}
			return {
				name: "Git Conflicts",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to check Dolt conflicts",
				detail: errText,
				fix: "",
				category: ""
			};
		}
		final tables = new Array<String>();
		var total = 0;
		while (q.rows.next()) {
			final tableName = go.NativePointer.of("");
			final num = go.NativePointer.of(0);
			if (q.rows.scan(tableName, num) == null && num.get() > 0) {
				tables.push('${tableName.get()} (${num.get()})');
				total += num.get();
			}
		}
		q.rows.closeNative();
		if (total == 0) {
			return {
				name: "Git Conflicts",
				status: DoctorRules.STATUS_OK,
				message: "No Dolt merge conflicts",
				detail: "",
				fix: "",
				category: ""
			};
		}
		return {
			name: "Git Conflicts",
			status: DoctorRules.STATUS_ERROR,
			message: 'Unresolved Dolt merge conflicts in ${tables.length} table(s)',
			detail: tables.join(", "),
			fix: "Resolve conflicts with 'bd dolt conflicts resolve' or 'dolt conflicts resolve --ours/--theirs'",
			category: ""
		};
	}

	// --- Deep Validation SQL Checks (`cmd/bd/doctor/deep.go`) ---

	static function checkParentConsistencyTx(ctx:Context, tx:Tx):DoctorCheck {
		final sql = 'SELECT d.issue_id, d.depends_on_id FROM (${dependencyUnionSql()}) d '
			+ 'WHERE d.type = \'parent-child\' AND ('
			+ '(d.dep_table = \'dependencies\' AND NOT EXISTS (SELECT 1 FROM issues WHERE id = d.issue_id)) '
			+ 'OR (d.dep_table = \'wisp_dependencies\' AND NOT EXISTS (SELECT 1 FROM wisps WHERE id = d.issue_id)) '
			+ 'OR (NOT EXISTS (SELECT 1 FROM issues WHERE id = d.depends_on_id) AND NOT EXISTS (SELECT 1 FROM wisps WHERE id = d.depends_on_id))'
			+ ') LIMIT 10';
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Parent Consistency",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to check parent consistency",
				detail: q.error.text(),
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final orphaned = new Array<String>();
		while (q.rows.next()) {
			final iid = go.NativePointer.of("");
			final pid = go.NativePointer.of("");
			if (q.rows.scan(iid, pid) == null)
				orphaned.push('${iid.get()}→${pid.get()}');
		}
		q.rows.closeNative();
		if (orphaned.length == 0) {
			return {
				name: "Parent Consistency",
				status: DoctorRules.STATUS_OK,
				message: "All parent-child relationships valid",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final sample = orphaned.length > 3 ? orphaned.slice(0, 3) : orphaned;
		return {
			name: "Parent Consistency",
			status: DoctorRules.STATUS_ERROR,
			message: 'Found ${orphaned.length} orphaned parent-child dependencies',
			detail: 'Examples: ${sample.join(", ")}',
			fix: "Run 'bd doctor --fix' to remove orphaned dependencies",
			category: DoctorServerView.CATEGORY_METADATA
		};
	}

	static function checkDependencyIntegrityTx(ctx:Context, tx:Tx):DoctorCheck {
		final sql = 'SELECT d.issue_id, d.depends_on_id, d.type FROM (${dependencyUnionSql()}) d WHERE ('
			+ '(d.dep_table = \'dependencies\' AND NOT EXISTS (SELECT 1 FROM issues WHERE id = d.issue_id)) '
			+ 'OR (d.dep_table = \'wisp_dependencies\' AND NOT EXISTS (SELECT 1 FROM wisps WHERE id = d.issue_id)) '
			+ 'OR (d.depends_on_id NOT LIKE \'external:%\' AND NOT EXISTS (SELECT 1 FROM issues WHERE id = d.depends_on_id) '
			+ 'AND NOT EXISTS (SELECT 1 FROM wisps WHERE id = d.depends_on_id))'
			+ ') LIMIT 10';
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Dependency Integrity",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to check dependency integrity",
				detail: q.error.text(),
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final broken = new Array<String>();
		while (q.rows.next()) {
			final iid = go.NativePointer.of("");
			final did = go.NativePointer.of("");
			final dt = go.NativePointer.of("");
			if (q.rows.scan(iid, did, dt) == null)
				broken.push('${iid.get()}→${did.get()} (${dt.get()})');
		}
		q.rows.closeNative();
		if (broken.length == 0) {
			return {
				name: "Dependency Integrity",
				status: DoctorRules.STATUS_OK,
				message: "All dependencies point to existing issues",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final sample = broken.length > 3 ? broken.slice(0, 3) : broken;
		return {
			name: "Dependency Integrity",
			status: DoctorRules.STATUS_ERROR,
			message: 'Found ${broken.length} broken dependencies',
			detail: 'Examples: ${sample.join(", ")}',
			fix: "Run 'bd repair-deps' to remove broken dependencies",
			category: DoctorServerView.CATEGORY_METADATA
		};
	}

	static function checkEpicCompletenessTx(ctx:Context, tx:Tx):DoctorCheck {
		final sql = 'SELECT e.id, e.title, COUNT(COALESCE(c.id, cw.id)) as total_children, '
			+ 'SUM(CASE WHEN COALESCE(c.status, cw.status) = \'closed\' THEN 1 ELSE 0 END) as closed_children '
			+ 'FROM issues e '
			+ 'JOIN (${dependencyUnionSql()}) d ON d.depends_on_id = e.id AND d.type = \'parent-child\' '
			+ 'LEFT JOIN issues c ON c.id = d.issue_id '
			+ 'LEFT JOIN wisps cw ON cw.id = d.issue_id '
			+ 'WHERE e.issue_type = \'epic\' AND e.status != \'closed\' AND COALESCE(c.id, cw.id) IS NOT NULL '
			+ 'GROUP BY e.id HAVING total_children > 0 AND total_children = closed_children LIMIT 20';
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Epic Completeness",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to check epic completeness",
				detail: q.error.text(),
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final completed = new Array<String>();
		while (q.rows.next()) {
			final id = go.NativePointer.of("");
			final title = go.NativePointer.of("");
			final total = go.NativePointer.of(0);
			final closed = go.NativePointer.of(0);
			if (q.rows.scan(id, title, total, closed) == null)
				completed.push('${id.get()} (${closed.get()}/${total.get()})');
		}
		q.rows.closeNative();
		if (completed.length == 0) {
			return {
				name: "Epic Completeness",
				status: DoctorRules.STATUS_OK,
				message: "No epics eligible for closure",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final sample = completed.length > 5 ? completed.slice(0, 5) : completed;
		return {
			name: "Epic Completeness",
			status: DoctorRules.STATUS_WARNING,
			message: 'Found ${completed.length} epics ready to close',
			detail: 'Examples: ${sample.join(", ")}',
			fix: "Run 'bd close <epic-id>' to close completed epics",
			category: DoctorServerView.CATEGORY_METADATA
		};
	}

	static function checkMailThreadIntegrityTx(ctx:Context, tx:Tx):DoctorCheck {
		final schemaQ = tx.queryNativeContext(ctx,
			"SELECT COUNT(DISTINCT TABLE_NAME) FROM INFORMATION_SCHEMA.COLUMNS " +
			"WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME IN ('dependencies', 'wisp_dependencies') AND COLUMN_NAME = 'thread_id'");
		if (schemaQ.error != null) {
			return {
				name: "Mail Thread Integrity",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to check thread integrity schema",
				detail: schemaQ.error.text(),
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final colCount = go.NativePointer.of(0);
		if (schemaQ.rows.next())
			schemaQ.rows.scan(colCount);
		schemaQ.rows.closeNative();
		if (colCount.get() != 2) {
			return {
				name: "Mail Thread Integrity",
				status: DoctorRules.STATUS_OK,
				message: "N/A (schema doesn't support thread_id)",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}

		final sql = 'SELECT d.thread_id, COUNT(*) as refs FROM (${dependencyUnionWithThreadSql()}) d '
			+ 'WHERE d.thread_id != \'\' AND d.thread_id IS NOT NULL '
			+ 'AND NOT EXISTS (SELECT 1 FROM issues WHERE id = d.thread_id) '
			+ 'AND NOT EXISTS (SELECT 1 FROM wisps WHERE id = d.thread_id) '
			+ 'GROUP BY d.thread_id LIMIT 10';
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null) {
			return {
				name: "Mail Thread Integrity",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to check thread integrity",
				detail: q.error.text(),
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final orphaned = new Array<String>();
		var totalRefs = 0;
		while (q.rows.next()) {
			final tid = go.NativePointer.of("");
			final refs = go.NativePointer.of(0);
			if (q.rows.scan(tid, refs) == null) {
				orphaned.push('${tid.get()} (${refs.get()} refs)');
				totalRefs += refs.get();
			}
		}
		q.rows.closeNative();
		if (orphaned.length == 0) {
			return {
				name: "Mail Thread Integrity",
				status: DoctorRules.STATUS_OK,
				message: "All thread references valid",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final sample = orphaned.length > 3 ? orphaned.slice(0, 3) : orphaned;
		return {
			name: "Mail Thread Integrity",
			status: DoctorRules.STATUS_WARNING,
			message: 'Found ${totalRefs} orphaned thread references',
			detail: 'Threads: ${sample.join(", ")}',
			fix: "Clear orphaned thread_id values in dependencies",
			category: DoctorServerView.CATEGORY_METADATA
		};
	}

	static function checkMoleculeIntegrityTx(ctx:Context, tx:Tx):DoctorCheck {
		final q = tx.queryNativeContext(ctx,
			"SELECT DISTINCT i.id, i.title FROM issues i LEFT JOIN labels l ON l.issue_id = i.id " +
			"WHERE (i.issue_type = 'molecule' OR l.label = 'beads:template') LIMIT 100");
		if (q.error != null) {
			return {
				name: "Molecule Integrity",
				status: DoctorRules.STATUS_WARNING,
				message: "Unable to find molecules",
				detail: q.error.text(),
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		final molIds = new Array<String>();
		while (q.rows.next()) {
			final id = go.NativePointer.of("");
			final title = go.NativePointer.of("");
			if (q.rows.scan(id, title) == null)
				molIds.push(id.get());
		}
		q.rows.closeNative();
		if (molIds.length == 0) {
			return {
				name: "Molecule Integrity",
				status: DoctorRules.STATUS_OK,
				message: "No molecules to validate",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}

		final broken = new Array<String>();
		final ph = [for (_ in molIds) "?"].join(",");
		final args:Array<Dynamic> = [for (id in molIds) (id : Dynamic)];
		final brokenSql = 'SELECT d.depends_on_id, COUNT(*) AS orphan_count FROM (${dependencyUnionSql()}) d '
			+ 'WHERE d.depends_on_id IN (${ph}) AND d.type = \'parent-child\' '
			+ 'AND NOT EXISTS (SELECT 1 FROM issues WHERE id = d.issue_id) '
			+ 'AND NOT EXISTS (SELECT 1 FROM wisps WHERE id = d.issue_id) '
			+ 'GROUP BY d.depends_on_id';
		final bq = tx.queryNativeContext(ctx, brokenSql, ...args);
		if (bq.error == null) {
			while (bq.rows.next()) {
				final mid = go.NativePointer.of("");
				final cnt = go.NativePointer.of(0);
				if (bq.rows.scan(mid, cnt) == null)
					broken.push('${mid.get()} (${cnt.get()} missing children)');
			}
			bq.rows.closeNative();
		}

		if (broken.length > 0) {
			final sample = broken.length > 3 ? broken.slice(0, 3) : broken;
			return {
				name: "Molecule Integrity",
				status: DoctorRules.STATUS_ERROR,
				message: 'Found ${broken.length} molecules with missing children',
				detail: 'Examples: ${sample.join(", ")}',
				fix: "Run 'bd repair-deps' to clean up orphaned relationships",
				category: DoctorServerView.CATEGORY_METADATA
			};
		}
		return {
			name: "Molecule Integrity",
			status: DoctorRules.STATUS_OK,
			message: '${molIds.length} molecules validated',
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_METADATA
		};
	}

	// --- Additional Full-Doctor Checks ---

	static function checkInstallation(absPath:String, beadsDir:String):DoctorCheck {
		if (OsPkg.stat(beadsDir).value2 != null) {
			var prefix = FilepathPkg.base(absPath);
			while (StringTools.endsWith(prefix, "-"))
				prefix = prefix.substr(0, prefix.length - 1);
			return {
				name: "Installation",
				status: DoctorRules.STATUS_ERROR,
				message: "No .beads/ directory found",
				detail: "",
				fix: 'Run \'bd init --prefix ${prefix}\' to initialize beads',
				category: DoctorServerView.CATEGORY_CORE
			};
		}
		return {
			name: "Installation",
			status: DoctorRules.STATUS_OK,
			message: ".beads/ directory found",
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_CORE
		};
	}

	static function checkGitHooksSummary(absPath:String, cliVersion:String):DoctorCheck {
		final quick = DoctorRunner.checkHooksQuick(absPath, cliVersion);
		if (quick != "") {
			return {
				name: "Git Hooks",
				status: DoctorRules.STATUS_WARNING,
				message: quick,
				detail: "",
				fix: "Run 'bd hooks install' or 'bd doctor --fix' to update hooks",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		return {
			name: "Git Hooks",
			status: DoctorRules.STATUS_OK,
			message: "Git hooks OK",
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_GIT
		};
	}

	static function checkDatabaseVersionTx(ctx:Context, tx:Tx, cliVersion:String):DoctorCheck {
		return switch SqlCustomConfigReader.readLocalMetadata(ctx, tx, "bd_version") {
			case Failure(err):
				{
					name: "Database",
					status: DoctorRules.STATUS_ERROR,
					message: "Unable to read database version",
					detail: 'Storage: Dolt\n\nError: ${err}',
					fix: "Database may be corrupted. Run 'bd doctor --fix' to recover",
					category: DoctorServerView.CATEGORY_CORE
				};
			case Success(dbVersion):
				if (dbVersion == "") {
					{
						name: "Database",
						status: DoctorRules.STATUS_OK,
						message: "bd_version not yet stamped (will self-heal on next startup)",
						detail: "Storage: Dolt",
						fix: "",
						category: DoctorServerView.CATEGORY_CORE
					};
				} else if (dbVersion != cliVersion) {
					{
						name: "Database",
						status: DoctorRules.STATUS_WARNING,
						message: 'version ${dbVersion} (CLI: ${cliVersion})',
						detail: "Storage: Dolt",
						fix: "Update bd CLI and re-run (dolt metadata will be updated automatically)",
						category: DoctorServerView.CATEGORY_CORE
					};
				} else {
					{
						name: "Database",
						status: DoctorRules.STATUS_OK,
						message: 'version ${dbVersion}',
						detail: "Storage: Dolt",
						fix: "",
						category: DoctorServerView.CATEGORY_CORE
					};
				}
		};
	}

	static function checkSchemaCompatTx(ctx:Context, tx:Tx):DoctorCheck {
		final q = tx.queryNativeContext(ctx, "SELECT COUNT(*) FROM issues");
		if (q.error != null) {
			return {
				name: "Schema Compatibility",
				status: DoctorRules.STATUS_ERROR,
				message: "Database schema is incomplete or incompatible",
				detail: 'Storage: Dolt\n\nError: ${q.error.text()}',
				fix: "Run 'bd doctor --fix' to attempt repair. If schema is incompatible, export data first with 'bd export'",
				category: DoctorServerView.CATEGORY_CORE
			};
		}
		q.rows.closeNative();
		return {
			name: "Schema Compatibility",
			status: DoctorRules.STATUS_OK,
			message: "Basic queries succeeded",
			detail: "Storage: Dolt",
			fix: "",
			category: DoctorServerView.CATEGORY_CORE
		};
	}

	static function checkDatabaseIntegrityTx(ctx:Context, tx:Tx):DoctorCheck {
		switch SqlCustomConfigReader.readLocalMetadata(ctx, tx, "bd_version") {
			case Failure(err):
				return {
					name: "Database Integrity",
					status: DoctorRules.STATUS_ERROR,
					message: "Basic query failed",
					detail: 'Storage: Dolt\n\nError: ${err}',
					fix: "",
					category: DoctorServerView.CATEGORY_CORE
				};
			case Success(_):
		}
		switch SqlCustomConfigReader.readIssueTotal(ctx, tx) {
			case Failure(err):
				return {
					name: "Database Integrity",
					status: DoctorRules.STATUS_ERROR,
					message: "Basic query failed",
					detail: 'Storage: Dolt\n\nError: ${err}',
					fix: "",
					category: DoctorServerView.CATEGORY_CORE
				};
			case Success(_):
		}
		return {
			name: "Database Integrity",
			status: DoctorRules.STATUS_OK,
			message: "Basic query check passed",
			detail: "Storage: Dolt",
			fix: "",
			category: DoctorServerView.CATEGORY_CORE
		};
	}

	static function checkDependencyCyclesTx(ctx:Context, tx:Tx):DoctorCheck {
		return switch SqlCycleReader.readSqlCycles(ctx, tx) {
			case Failure(err):
				{
					name: "Dependency Cycles",
					status: DoctorRules.STATUS_WARNING,
					message: "Unable to check dependency cycles",
					detail: err,
					fix: "",
					category: DoctorServerView.CATEGORY_METADATA
				};
			case Success(cycles):
				if (cycles.length == 0) {
					{
						name: "Dependency Cycles",
						status: DoctorRules.STATUS_OK,
						message: "No dependency cycles detected",
						detail: "",
						fix: "",
						category: DoctorServerView.CATEGORY_METADATA
					};
				} else {
					{
						name: "Dependency Cycles",
						status: DoctorRules.STATUS_ERROR,
						message: 'Found ${cycles.length} circular dependency cycle(s)',
						detail: "Circular blocking dependencies prevent tasks from becoming ready",
						fix: "Run 'bd dep cycles' to inspect and break circular dependencies",
						category: DoctorServerView.CATEGORY_METADATA
					};
				}
		};
	}

	static function checkBlockedConsistencyTx(ctx:Context, tx:Tx):DoctorCheck {
		var total = 0;
		for (plane in [
			{
				table: "issues",
				alias: "i",
				depTable: "dependencies",
				optional: false
			},
			{
				table: "wisps",
				alias: "w",
				depTable: "wisp_dependencies",
				optional: true
			}
		]) {
			final sql = countStaleIsBlockedSql(plane.table, plane.alias, plane.depTable);
			final q = tx.queryNativeContext(ctx, sql);
			if (q.error != null) {
				if (plane.optional && isTableNotExist(q.error))
					continue;
				return {
					name: "Blocked State",
					status: DoctorRules.STATUS_WARNING,
					message: "Unable to check is_blocked consistency",
					detail: q.error.text(),
					fix: "",
					category: DoctorServerView.CATEGORY_DATA
				};
			}
			final cnt = go.NativePointer.of(0);
			if (q.rows.next())
				q.rows.scan(cnt);
			q.rows.closeNative();
			total += cnt.get();
		}
		if (total == 0) {
			return {
				name: "Blocked State",
				status: DoctorRules.STATUS_OK,
				message: "is_blocked flags consistent with dependency graph",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_DATA
			};
		}
		return {
			name: "Blocked State",
			status: DoctorRules.STATUS_WARNING,
			message: '${total} issue/wisp row(s) have a stale is_blocked flag — \'bd ready\' may hide ready work or show blocked work',
			detail: "is_blocked is derived from the dependency graph; a skipped post-pull recompute can leave it stale",
			fix: "Run: bd doctor --fix (or 'bd recompute-blocked', which also works in embedded mode)",
			category: DoctorServerView.CATEGORY_DATA
		};
	}

	static function countStaleIsBlockedSql(table:String, alias:String, depTable:String):String {
		final disj = 'EXISTS (SELECT 1 FROM ${depTable} d JOIN issues t ON t.id = d.depends_on_issue_id '
			+ 'WHERE d.issue_id = ${alias}.id AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') '
			+ 'AND t.status <> \'closed\' AND t.status <> \'pinned\') '
			+ 'OR EXISTS (SELECT 1 FROM ${depTable} d JOIN wisps t ON t.id = d.depends_on_wisp_id '
			+ 'WHERE d.issue_id = ${alias}.id AND (d.type = \'blocks\' OR d.type = \'conditional-blocks\') '
			+ 'AND t.status <> \'closed\' AND t.status <> \'pinned\') '
			+ 'OR EXISTS (SELECT 1 FROM ${depTable} d JOIN issues p ON p.id = d.depends_on_issue_id '
			+ 'WHERE d.issue_id = ${alias}.id AND d.type = \'parent-child\' AND p.is_blocked = 1) '
			+ 'OR EXISTS (SELECT 1 FROM ${depTable} d JOIN wisps p ON p.id = d.depends_on_wisp_id '
			+ 'WHERE d.issue_id = ${alias}.id AND d.type = \'parent-child\' AND p.is_blocked = 1) '
			+ 'OR EXISTS (SELECT 1 FROM ${depTable} d WHERE d.issue_id = ${alias}.id AND d.type = \'waits-for\' '
			+ 'AND (${WAITS_FOR_GATE_SQL}))';
		return 'SELECT COUNT(*) FROM ${table} ${alias} WHERE '
			+ '(${alias}.is_blocked = 0 AND ${alias}.status <> \'closed\' AND ${alias}.status <> \'pinned\' AND (${disj})) '
			+ 'OR (${alias}.is_blocked = 1 AND (${alias}.status = \'closed\' OR ${alias}.status = \'pinned\' OR NOT (${disj})))';
	}

	static function checkPermissions(beadsDir:String, storeAccessible:Bool):DoctorCheck {
		final created = OsPkg.createTemp(beadsDir, ".doctor-test-write-*");
		var probeOk = false;
		if (created.value2 == null && created.value1 != null) {
			final probeFile = created.value1;
			final probePath = probeFile.name();
			final wr = probeFile.writeString("test");
			final closeErr = probeFile.close();
			OsPkg.remove(probePath);
			probeOk = wr.value2 == null && closeErr == null;
		}
		if (!probeOk) {
			return {
				name: "Permissions",
				status: DoctorRules.STATUS_ERROR,
				message: ".beads/ directory is not writable",
				detail: "",
				fix: "Run 'bd doctor --fix' to fix permissions",
				category: DoctorServerView.CATEGORY_CORE
			};
		}
		if (!storeAccessible) {
			return {
				name: "Permissions",
				status: DoctorRules.STATUS_ERROR,
				message: "Unable to verify Dolt server-backed database permissions",
				detail: "",
				fix: "Check 'bd dolt status' for server availability, then re-run 'bd doctor'",
				category: DoctorServerView.CATEGORY_CORE
			};
		}
		return {
			name: "Permissions",
			status: DoctorRules.STATUS_OK,
			message: "All permissions OK",
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_CORE
		};
	}

	static function checkStaleLockFiles(beadsDir:String):DoctorCheck {
		final staleFiles = new Array<String>();
		final details = new Array<String>();
		final readRes = OsPkg.readDir(beadsDir);
		if (readRes.value2 == null) {
			final entries = readRes.value1;
			for (i in 0...entries.length) {
				final entry = entries[i];
				if (entry.isDir())
					continue;
				final name = entry.name();
				final infoRes = entry.info();
				if (infoRes.value2 != null || infoRes.value1 == null)
					continue;
				final ageSec = TimePkg.since(infoRes.value1.modTime()).seconds();
				if (DoctorFixRules.isStaleLockAgeSeconds(name, ageSec)) {
					staleFiles.push(name);
					details.push('${name}: age ${Std.int(ageSec)}s');
				}
			}
		}
		if (staleFiles.length == 0) {
			return {
				name: "Lock Files",
				status: DoctorRules.STATUS_OK,
				message: "No stale lock files",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_RUNTIME
			};
		}
		return {
			name: "Lock Files",
			status: DoctorRules.STATUS_WARNING,
			message: '${staleFiles.length} stale lock file(s): ${staleFiles.join(", ")}',
			detail: details.join("; "),
			fix: "Run 'bd doctor --fix' to remove stale lock files, or delete manually from .beads/",
			category: DoctorServerView.CATEGORY_RUNTIME
		};
	}

	static function checkBeadsGitignore(beadsDir:String):DoctorCheck {
		final read = OsPkg.readFile(FilepathPkg.join(beadsDir, ".gitignore"));
		if (read.value2 != null) {
			return {
				name: "Gitignore",
				status: DoctorRules.STATUS_WARNING,
				message: ".beads/.gitignore not found",
				detail: "",
				fix: "Run: bd init (safe to re-run) or bd doctor --fix",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		final missing = DoctorFixRules.missingBeadsGitignorePatterns(BytesPkg.newBuffer(read.value1).stringValue());
		if (missing.length > 0) {
			return {
				name: "Gitignore",
				status: DoctorRules.STATUS_WARNING,
				message: "Outdated .beads/.gitignore (missing required patterns)",
				detail: 'Missing: ${missing.join(", ")}',
				fix: "Run: bd doctor --fix or bd init (safe to re-run)",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		return {
			name: "Gitignore",
			status: DoctorRules.STATUS_OK,
			message: "Up to date",
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_GIT
		};
	}

	static function checkProjectGitignore(absPath:String):DoctorCheck {
		final path = FilepathPkg.join(absPath, ".gitignore");
		final read = OsPkg.readFile(path);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2)) {
				return {
					name: "Project Gitignore",
					status: DoctorRules.STATUS_WARNING,
					message: "No project .gitignore found — Dolt/credential files may be committed accidentally",
					detail: "",
					fix: "Run: bd init (safe to re-run) or bd doctor --fix",
					category: DoctorServerView.CATEGORY_GIT
				};
			}
			return {
				name: "Project Gitignore",
				status: DoctorRules.STATUS_WARNING,
				message: 'Cannot read project .gitignore: ${read.value2.text()}',
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		final missing = DoctorFixRules.missingProjectGitignorePatterns(BytesPkg.newBuffer(read.value1).stringValue());
		if (missing.length > 0) {
			return {
				name: "Project Gitignore",
				status: DoctorRules.STATUS_WARNING,
				message: "Project .gitignore missing required exclusion patterns",
				detail: 'Missing: ${missing.join(", ")}',
				fix: "Run: bd doctor --fix or bd init (safe to re-run)",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		return {
			name: "Project Gitignore",
			status: DoctorRules.STATUS_OK,
			message: "Dolt and credential files excluded",
			detail: "",
			fix: "",
			category: DoctorServerView.CATEGORY_GIT
		};
	}

	static function checkGitUntrackedRuntimeFile(absPath:String, filePath:String, checkName:String, shortName:String):DoctorCheck {
		if (OsPkg.stat(filePath).value2 != null) {
			return {
				name: checkName,
				status: DoctorRules.STATUS_OK,
				message: 'No ${shortName} file present',
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		final cmd = ExecPkg.command("git", "ls-files", filePath);
		cmd.dir = absPath;
		final out = cmd.output();
		if (out.value2 != null) {
			return {
				name: checkName,
				status: DoctorRules.STATUS_OK,
				message: "N/A (not a git repository)",
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		if (goTrimSpace(BytesPkg.newBuffer(out.value1).stringValue()) == "") {
			return {
				name: checkName,
				status: DoctorRules.STATUS_OK,
				message: '${shortName} file not tracked (correct)',
				detail: "",
				fix: "",
				category: DoctorServerView.CATEGORY_GIT
			};
		}
		return {
			name: checkName,
			status: DoctorRules.STATUS_WARNING,
			message: '${shortName} file is tracked by git',
			detail: 'The .beads/${shortName} file is local runtime state that should not be committed.',
			fix: 'Run \'bd doctor --fix\' to untrack, or manually: git rm --cached .beads/${shortName}',
			category: DoctorServerView.CATEGORY_GIT
		};
	}

	static function checkClassicArtifactsSummary(absPath:String):DoctorCheck {
		return switch DoctorRunner.scanForArtifacts(absPath) {
			case Failure(_):
				{
					name: "Classic Artifacts",
					status: DoctorRules.STATUS_OK,
					message: "No classic artifacts detected",
					detail: "",
					fix: "",
					category: DoctorServerView.CATEGORY_MAINTENANCE
				};
			case Success(report):
				if (report.totalCount == 0) {
					{
						name: "Classic Artifacts",
						status: DoctorRules.STATUS_OK,
						message: "No classic artifacts detected",
						detail: "",
						fix: "",
						category: DoctorServerView.CATEGORY_MAINTENANCE
					};
				} else {
					{
						name: "Classic Artifacts",
						status: DoctorRules.STATUS_WARNING,
						message: '${report.totalCount} classic artifact(s) detected (${report.safeDeleteCount} safe to delete)',
						detail: "",
						fix: "Run 'bd doctor --check=artifacts --clean' to remove safe-to-delete artifacts",
						category: DoctorServerView.CATEGORY_MAINTENANCE
					};
				}
		};
	}

	static function querySingleIntOrZero(ctx:Context, tx:Tx, sql:String):Int {
		final q = tx.queryNativeContext(ctx, sql);
		if (q.error != null)
			return 0;
		final ptr = go.NativePointer.of(0);
		if (q.rows.next())
			q.rows.scan(ptr);
		q.rows.closeNative();
		return ptr.get();
	}

	static function nullInt64ToInt(v:NullInt64):Int {
		if (!v.valid)
			return 0;
		final parsed = Std.parseInt(StrconvPkg.formatInt(v.value, 10));
		return parsed != null ? parsed : 0;
	}

	static function withCategory(check:DoctorCheck, category:String):DoctorCheck {
		return {
			name: check.name,
			status: check.status,
			message: check.message,
			detail: check.detail,
			fix: check.fix,
			category: category
		};
	}

	static function mapField(fields:Map<String, String>, key:String):String {
		final v = fields.get(key);
		return v != null ? v : "";
	}

	/** Reads fallback Dolt server password from credentials file `[host:port]` (`GetDoltServerPasswordForPort`). */
	static function readCredentialsPasswordForHostPort(host:String, port:Int):String {
		var credPath = environmentValue("BEADS_CREDENTIALS_FILE");
		if (credPath == "") {
			final home = OsPkg.userHomeDir();
			if (home.value2 == null && home.value1 != "")
				credPath = FilepathPkg.join(home.value1, ".config", "beads", "credentials");
		}
		if (credPath == "")
			return "";
		final read = OsPkg.readFile(credPath);
		if (read.value2 != null)
			return "";
		return parseCredentialsPassword(BytesPkg.newBuffer(read.value1).stringValue(), '${host}:${port}');
	}
}
