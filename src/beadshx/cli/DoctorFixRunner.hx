package beadshx.cli;

import beadshx.cli.DoctorFixRules.ArtifactCleanupAction;
import beadshx.cli.DoctorFixRules.InteractiveFixChoice;
import beadshx.cli.DoctorRules.DoctorCheck;
import beadshx.cli.DoctorRunner.BoundedFileRead;
import beadshx.cli.DoctorServerView.ValidateCheckEntry;
import beadshx.cli.ExportView.escapeJsonHtml;
import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bufio.BufioPkg;
import beadshx.nativeextern.bufio.Scanner;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.database.sql.NullString;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.term.TermPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.AtomicFileWriter;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.DatabaseErrors.isTableNotExist;
import beadshx.store.EmbeddedWriteAccess;
import beadshx.store.IssueListItem;
import beadshx.store.SqlBlockedState;
import beadshx.store.SqlBlockedState.AffectedBlockedIds;
import beadshx.store.SqlBlockedState.AffectedBlockedLookup;
import beadshx.store.SqlBlockedState.BlockedUpdateOutcome;
import beadshx.store.SqlDeleteWriter;
import beadshx.store.StoreResult;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;
import beadshx.workspace.WorkspaceConfigFile.doltServerMode;
import beadshx.workspace.WorkspaceConfigFile.readConfigFile;
import haxe.Json;

/** Execution flags governing `DoctorFixRunner.applyFixes` (`cmd/bd/doctor_fix.go`). */
typedef DoctorFixOptions = {
	final yes:Bool;
	final interactive:Bool;
	final verbose:Bool;
	final fixChildParent:Bool;
}

/** Resolved SQL repair target distinguishing embedded Dolt, read-only server mode, and missing workspace. */
private enum SqlFixTarget {
	FixTargetEmbedded(beadsDir:String, database:String);
	FixTargetServerUnsupported(database:String);
	FixTargetNoWorkspace(path:String);
}

/**
	Confined `@:goNative` mutating cleanup and repair runner for `bd doctor`
	Slice 2 (`beadshx-m12-07`):
	- `--check=artifacts --clean` (`cmd/bd/doctor/fix/artifacts.go`)
	- `--check=pollution --clean` backup to `.beads/pollution-backup.jsonl` and
	  transactional deletion via `EmbeddedWriteAccess.runTx` (`cmd/bd/doctor_pollution.go`)
	- Core `--fix` engine (`cmd/bd/doctor_fix.go`, `cmd/bd/doctor_validate.go`):
	  `orderDoctorFixes`, non-TTY & interactive confirmation, gitignore, project
	  gitignore, metadata config, permissions, lock files, redirect/last-touched
	  tracking, classic artifacts, and transactional DB fixes.

	Why: isolates all filesystem mutations, TTY/stdin interaction, and embedded
	`UnitOfWorkTx` writes behind one `@:goNative` boundary while `DoctorFixRules`
	and `DoctorServerView` remain pure and `--interp`-verified.
**/
@:goNative
final class DoctorFixRunner {
	static inline final MODE_0700 = 0x1c0;
	static inline final MODE_0600 = 0x180;
	static inline final DEP_TARGET_EXPR = "COALESCE(depends_on_issue_id, depends_on_wisp_id, depends_on_external)";
	static final ISSUE_DELETE_CASCADE_TABLES = [
		"issues",
		"dependencies",
		"labels",
		"comments",
		"events",
		"provenance_events",
		"child_counters",
		"issue_snapshots",
		"compaction_snapshots"
	];

	/**
		Reports whether `os.Stdin` is attached to an interactive terminal
		(`term.IsTerminal(int(os.Stdin.Fd()))`).

		@return `true` when stdin is a TTY.
	**/
	public static function isStdinTerminal():Bool {
		return OsPkg.stdin != null && TermPkg.isTerminal(go.NativeUintptr.toInt(OsPkg.stdin.fd()));
	}

	/**
		Reads one line from `os.Stdin`, or returns `null` on EOF or read error.

		@return Line text without trailing newline, or `null` at EOF.
	**/
	public static function readLineFromStdin():Null<String> {
		if (OsPkg.stdin == null)
			return null;
		final scanner = BufioPkg.newScanner(OsPkg.stdin);
		if (!scanner.scan())
			return null;
		return scanner.text();
	}

	/**
		Removes safe-to-delete classic beads artifacts beneath `rootPath` matching
		`fix.ClassicArtifacts` (`cmd/bd/doctor/fix/artifacts.go:15-295`).

		Safety invariants:
		- Never removes `issues.jsonl`, non-empty `interactions.jsonl`, or `beads.db`.
		- Preserves `redirect`, `.gitkeep`, and `metadata.json` when `redirect`
		  co-exists in a redirect-expected `.beads` directory (`#4692`).
		- Rejects any child path escaping its parent `.beads` directory.

		@param rootPath Absolute target root directory.
		@param writeStdout Stdout sink for per-file removal/skip lines and summary.
		@return `Success(true)` when zero removal errors occurred; `Failure` otherwise.
	**/
	public static function cleanClassicArtifacts(rootPath:String, writeStdout:String->Void):StoreResult<Bool> {
		final counts = {removed: 0, skipped: 0, errors: 0};
		final rootStat = OsPkg.lstat(rootPath);
		final rootInfo = rootStat.value1;
		if (rootStat.value2 == null && rootInfo != null) {
			if (rootInfo.mode().isSymlink())
				return Failure('refusing to clean artifacts through symlinked root path: ${rootPath}');
			walkCleanArtifacts(rootPath, rootInfo.isDir(), counts, writeStdout);
		}
		writeStdout('  Artifact cleanup: ${counts.removed} removed, ${counts.skipped} skipped, ${counts.errors} errors\n');
		if (counts.skipped > 0)
			writeStdout("  Skipped items may need manual review (e.g., issues.jsonl in dolt dirs, beads.db files)\n");
		if (counts.errors > 0)
			return Failure('${counts.errors} artifact(s) could not be removed');
		return Success(true);
	}

	/**
		Writes detected polluted issues as newline-delimited JSON to `backupPath`
		matching `backupPollutedIssues` (`cmd/bd/detect_pollution.go:99-121`).

		@param backupPath Target JSONL file path (e.g. `<dir>/.beads/pollution-backup.jsonl`).
		@param issues Full `IssueListItem` records for the flagged polluted issues.
		@return `Success(true)` on success, or `Failure` on file creation/write error.
	**/
	public static function backupPollutedIssues(backupPath:String, issues:Array<IssueListItem>):StoreResult<Bool> {
		final symErr = InitRunner.refuseSymlink(backupPath);
		if (symErr != null)
			return Failure('failed to create backup file: ${symErr}');
		final buf = new StringBuf();
		for (issue in issues) {
			buf.add(renderPollutedIssueJsonLine(issue));
			buf.add("\n");
		}
		return switch AtomicFileWriter.writeString(backupPath, buf.toString(), MODE_0600) {
			case AtomicWritten: Success(true);
			case AtomicCreateFailed(msg): Failure('failed to create backup file: ${msg}');
			case AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): Failure('failed to write backup file: ${msg}');
		};
	}

	/**
		Deletes each flagged polluted issue ID via `EmbeddedWriteAccess.runTx`
		delegating directly to `SqlDeleteWriter.deleteInTx` so pollution cleanup
		gets full `bd_events_journal` recording, `[deleted:<id>]` neighbor text
		rewriting, FK-cascade table dirty marking (never marking `leases` dirty),
		and `is_blocked` recomputation (`cmd/bd/doctor_pollution.go:130-137`).

		Logs individual delete errors to `writeStderr` and continues so partial
		progress matches upstream.

		@param beadsDir Resolved `.beads` directory.
		@param databaseName Dolt database name.
		@param ids Polluted issue IDs to delete.
		@param actor Resolved CLI actor recorded for neighbor reference rewrites.
		@param commitNow Whether Dolt auto-commit is enabled for each deletion.
		@param writeStderr Stderr sink for per-issue error lines.
		@return Count of successfully deleted issues.
	**/
	public static function deletePollutedIssuesEmbedded(beadsDir:String, databaseName:String, ids:Array<String>, actor:String, commitNow:Bool,
			writeStderr:String->Void):Int {
		var deleted = 0;
		for (id in ids) {
			switch EmbeddedWriteAccess.runTx(beadsDir, databaseName,
				tx -> SqlDeleteWriter.deleteInTx(tx, beadsDir, [id], actor, false, true, false, commitNow)) {
				case Success(res):
					if (res != null && res.deleted > 0)
						deleted += res.deleted;
					else
						deleted++;
				case Failure(message):
					writeStderr('Error deleting ${id}: ${message}\n');
			}
		}
		return deleted;
	}

	/**
		Applies fixable issues from a full `bd doctor` run (`applyFixes`,
		`cmd/bd/doctor_fix.go:56-111`), honoring `--yes`, `-i`/`--interactive`,
		non-TTY refusal, and deterministic `orderDoctorFixes` priority ordering.

		@param absPath Absolute target workspace path.
		@param checks All diagnostic checks collected by `bd doctor`.
		@param options Fix execution options (`yes`, `interactive`, `verbose`, `fixChildParent`).
		@param output Output port for stdout and stderr.
		@param styles Active terminal styles.
	**/
	public static function applyFixes(absPath:String, checks:Array<DoctorCheck>, options:DoctorFixOptions, output:OutputPort, styles:TerminalStyles):Void {
		final fixable = DoctorFixRules.collectFixableChecks(checks);
		if (fixable.length == 0) {
			output.writeStdout("\nNo fixable issues found.\n");
			return;
		}

		output.writeStdout(DoctorServerView.renderFixableList(fixable));

		if (options.interactive) {
			applyFixesInteractive(absPath, fixable, options, output, styles);
			return;
		}

		if (!options.yes) {
			if (!isStdinTerminal()) {
				output.writeStderr(DoctorFixRules.renderNonTtyFixRefusal(styles, false));
				return;
			}
			output.writeStdout('\nThis will attempt to fix ${fixable.length} issue(s). Continue? (Y/n): ');
			final line = readLineFromStdin();
			if (line == null) {
				output.writeStderr("Error reading input: EOF\n");
				return;
			}
			if (!DoctorFixRules.isConfirmFixAccepted(line)) {
				output.writeStdout("Fix canceled.\n");
				return;
			}
		}

		output.writeStdout("\nApplying fixes...\n");
		applyFixList(absPath, fixable, options, output, styles);
	}

	/**
		Applies fixable issues from `bd doctor --check=validate --fix`
		(`applyValidateFixes`, `cmd/bd/doctor_validate.go:142-185`).

		@param absPath Absolute target workspace path.
		@param entries Validate check entries with `fixable` flags.
		@param yes Whether `-y`/`--yes` skips confirmation.
		@param verbose Whether `-v`/`--verbose` prints per-item repairs.
		@param output Output port for stdout and stderr.
		@param styles Active terminal styles.
	**/
	public static function applyValidateFixes(absPath:String, entries:Array<ValidateCheckEntry>, yes:Bool, verbose:Bool, output:OutputPort,
			styles:TerminalStyles):Void {
		final fixable = new Array<DoctorCheck>();
		for (entry in entries) {
			if (entry.fixable && entry.check.status != DoctorRules.STATUS_OK)
				fixable.push(entry.check);
		}
		if (fixable.length == 0)
			return;

		if (!yes) {
			if (!isStdinTerminal()) {
				output.writeStderr(DoctorFixRules.renderNonTtyFixRefusal(styles, true));
				return;
			}
			output.writeStdout(DoctorServerView.renderFixableList(fixable));
			output.writeStdout('\nThis will attempt to fix ${fixable.length} issue(s). Continue? (Y/n): ');
			final line = readLineFromStdin();
			if (line == null) {
				output.writeStderr("Error reading input: EOF\n");
				return;
			}
			if (!DoctorFixRules.isConfirmFixAccepted(line)) {
				output.writeStdout("Fix canceled.\n");
				return;
			}
		}

		output.writeStdout("\nApplying fixes...\n");
		applyFixList(absPath, fixable, {
			yes: yes,
			interactive: false,
			verbose: verbose,
			fixChildParent: false
		}, output, styles);
	}

	/**
		Orders `fixes` via `DoctorFixRules.orderDoctorFixes` (pinning `Blocked State`
		last at priority `1001`) and dispatches each repair action
		(`applyFixList`, `cmd/bd/doctor_fix.go:259-435`).

		@param absPath Absolute target workspace path.
		@param fixes Unordered list of approved fixable checks.
		@param options Fix execution options.
		@param output Output port for stdout and stderr.
		@param styles Active terminal styles.
	**/
	public static function applyFixList(absPath:String, fixes:Array<DoctorCheck>, options:DoctorFixOptions, output:OutputPort, styles:TerminalStyles):Void {
		final ordered = DoctorFixRules.orderDoctorFixes(fixes);
		var fixedCount = 0;
		var errorCount = 0;

		for (check in ordered) {
			output.writeStdout('\nFixing ${check.name}...\n');
			var fixErr:Null<String> = null;
			var handledAdvisory = false;

			switch check.name {
				case "Metadata Config":
					fixErr = fixMissingMetadataJson(absPath, output.writeStdout);
				case "Gitignore":
					fixErr = fixBeadsGitignore(absPath);
				case "Project Gitignore":
					fixErr = fixProjectGitignore(absPath);
				case "Redirect Tracking":
					fixErr = fixGitUntrackFile(absPath, FilepathPkg.join(absPath, ".beads", "redirect"), "redirect file");
				case "Last-Touched Tracking":
					fixErr = fixGitUntrackFile(absPath, FilepathPkg.join(absPath, ".beads", "last-touched"), "last-touched file");
				case "Permissions":
					fixErr = fixPermissions(absPath);
				case "Lock Files":
					fixErr = fixStaleLockFiles(absPath, output.writeStdout);
				case "Classic Artifacts":
					switch cleanClassicArtifacts(absPath, output.writeStdout) {
						case Success(_):
						case Failure(msg): fixErr = msg;
					}
				case "Orphaned Dependencies":
					fixErr = fixOrphanedDependencies(absPath, options.verbose, output.writeStdout);
				case "Cross-Table Duplicates":
					fixErr = fixCrossTableDuplicates(absPath, options.verbose, output.writeStdout);
				case "Blocked State":
					fixErr = fixRecomputeBlocked(absPath, output.writeStdout);
				case "Child-Parent Dependencies":
					final guardMsg = DoctorFixRules.childParentOptInGuard(options.fixChildParent);
					if (guardMsg != null) {
						output.writeStdout(guardMsg);
						handledAdvisory = true;
					} else {
						fixErr = fixChildParentDependencies(absPath, options.verbose, output.writeStdout);
					}
				case "Sync Divergence":
					output.writeStdout("  ⚠ Sync divergence fix removed (Dolt-native sync)\n");
					handledAdvisory = true;
				case "JSONL Config":
					output.writeStdout("  ⚠ JSONL config migration removed (Dolt-native sync)\n");
					handledAdvisory = true;
				case "Untracked Files":
					output.writeStdout("  ⚠ Untracked JSONL fix removed (Dolt-native storage)\n");
					handledAdvisory = true;
				case "Duplicate Issues":
					output.writeStdout("  ⚠ Run 'bd duplicates' to review and merge duplicates\n");
					handledAdvisory = true;
				case "Test Pollution":
					output.writeStdout("  ⚠ Run 'bd doctor --check=pollution' to review and clean test issues\n");
					handledAdvisory = true;
				case "Git Conflicts":
					output.writeStdout("  ⚠ Resolve conflicts manually\n");
					handledAdvisory = true;
				case "Compaction Candidates":
					output.writeStdout("  ⚠ Run 'bd compact --analyze' to review candidates\n");
					handledAdvisory = true;
				case "Large Database":
					output.writeStdout("  ⚠ Run 'bd cleanup --older-than 90' to prune old closed issues\n");
					handledAdvisory = true;
				case _:
					output.writeStdout('  ⚠ No automatic fix available for ${check.name}\n');
					output.writeStdout('  Manual fix: ${check.fix}\n');
					handledAdvisory = true;
			}

			if (handledAdvisory)
				continue;

			if (fixErr != null) {
				errorCount++;
				output.writeStdout('  ${styles.renderFail("✗")} Error: ${fixErr}\n');
				output.writeStdout('  Manual fix: ${check.fix}\n');
			} else {
				fixedCount++;
				output.writeStdout('  ${styles.renderPass("✓")} Fixed\n');
			}
		}

		output.writeStdout(DoctorServerView.renderFixSummary(fixedCount, errorCount));
	}

	/** Interactive per-fix confirmation loop (`applyFixesInteractive`, `cmd/bd/doctor_fix.go:114-201`). */
	static function applyFixesInteractive(absPath:String, issues:Array<DoctorCheck>, options:DoctorFixOptions, output:OutputPort, styles:TerminalStyles):Void {
		if (!isStdinTerminal()) {
			output.writeStderr(DoctorFixRules.renderNonTtyInteractiveRefusal(styles));
			return;
		}
		final scanner:Null<Scanner> = OsPkg.stdin != null ? BufioPkg.newScanner(OsPkg.stdin) : null;
		var applyAll = false;
		final approved = new Array<DoctorCheck>();
		output.writeStdout(DoctorServerView.renderInteractiveIntro());

		for (i in 0...issues.length) {
			final issue = issues[i];
			output.writeStdout(DoctorServerView.renderInteractiveIssueCard(i, issues.length, issue, styles));
			if (applyAll) {
				output.writeStdout("  → Auto-approved (apply all)\n");
				approved.push(issue);
				continue;
			}
			output.writeStdout("\n  Apply this fix? [y/n/a/q]: ");
			if (scanner == null || !scanner.scan()) {
				output.writeStderr("Error reading input: EOF\n");
				if (approved.length > 0) {
					output.writeStdout('\nApplying ${approved.length} previously approved fix(es) before exit...\n');
					applyFixList(absPath, approved, options, output, styles);
				}
				return;
			}
			switch DoctorFixRules.parseInteractiveFixChoice(scanner.text()) {
				case ChoiceApprove:
					approved.push(issue);
					output.writeStdout("  → Approved\n");
				case ChoiceSkip:
					output.writeStdout("  → Skipped\n");
				case ChoiceApproveAll:
					applyAll = true;
					approved.push(issue);
					output.writeStdout("  → Approved (applying all remaining)\n");
				case ChoiceQuit:
					output.writeStdout("  → Quit\n");
					if (approved.length > 0) {
						output.writeStdout('\nApplying ${approved.length} approved fix(es)...\n');
						applyFixList(absPath, approved, options, output, styles);
					} else {
						output.writeStdout("\nNo fixes applied.\n");
					}
					return;
				case ChoiceUnrecognized:
					output.writeStdout("  → Skipped (unrecognized input)\n");
			}
			output.writeStdout("\n");
		}

		if (approved.length > 0) {
			output.writeStdout('\nApplying ${approved.length} approved fix(es)...\n');
			applyFixList(absPath, approved, options, output, styles);
		} else {
			output.writeStdout("\nNo fixes approved.\n");
		}
	}

	/** Recursive artifact cleanup walk matching `fix.ClassicArtifacts` (`cmd/bd/doctor/fix/artifacts.go:19-41`). */
	static function walkCleanArtifacts(path:String, isDir:Bool, counts:{removed:Int, skipped:Int, errors:Int}, writeStdout:String->Void):Void {
		if (!isDir)
			return;
		final base = FilepathPkg.base(path);
		if (base == ".git") {
			final wtDir = FilepathPkg.join(path, "beads-worktrees");
			final wtStat = OsPkg.lstat(wtDir);
			final wtInfo = wtStat.value1;
			if (wtStat.value2 == null && wtInfo != null && !wtInfo.mode().isSymlink() && wtInfo.isDir())
				walkCleanArtifacts(wtDir, true, counts, writeStdout);
			return;
		}
		if (base == "node_modules" || base == "vendor" || base == "__pycache__")
			return;
		if (base == ".beads") {
			cleanBeadsDirArtifacts(path, counts, writeStdout);
			return;
		}
		final readRes = OsPkg.readDir(path);
		if (readRes.value2 != null)
			return;
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			if (entry.type().isSymlink())
				continue;
			walkCleanArtifacts(FilepathPkg.join(path, entry.name()), entry.isDir(), counts, writeStdout);
		}
	}

	/** Cleans JSONL, SQLite, and redirect-cruft artifacts from one `.beads` dir. */
	static function cleanBeadsDirArtifacts(beadsDir:String, counts:{removed:Int, skipped:Int, errors:Int}, writeStdout:String->Void):Void {
		final hasDolt = DoctorRunner.hasDoltDir(beadsDir);
		final parent = FilepathPkg.dir(beadsDir);
		final grandparent = FilepathPkg.dir(parent);
		final hasRigSibling = isExistingDir(FilepathPkg.join(parent, "mayor")) || isExistingDir(FilepathPkg.join(parent, "polecats"));
		final hasCanonicalMayorRig = hasRigSibling && OsPkg.stat(FilepathPkg.join(parent, "mayor", "rig", ".beads")).value2 == null;
		final isRedirectExpected = DoctorRules.isRedirectExpectedLocation(FilepathPkg.base(parent), FilepathPkg.base(grandparent), hasRigSibling,
			hasCanonicalMayorRig);

		if (hasDolt)
			cleanJsonlArtifacts(beadsDir, counts, writeStdout);
		cleanSqliteArtifacts(beadsDir, counts, writeStdout);
		if (isRedirectExpected)
			cleanCruftBeadsDirFiles(beadsDir, counts, writeStdout);
	}

	static function cleanJsonlArtifacts(beadsDir:String, counts:{removed:Int, skipped:Int, errors:Int}, writeStdout:String->Void):Void {
		if (InitRunner.refuseSymlink(beadsDir) != null)
			return;
		final candidates = ["issues.jsonl.new", "interactions.jsonl", "issues.jsonl"];
		for (name in candidates) {
			final path = FilepathPkg.join(beadsDir, name);
			final stat = OsPkg.lstat(path);
			final info = stat.value1;
			if (stat.value2 != null || info == null || info.mode().isSymlink())
				continue;
			final sizeInt = StrconvPkg.formatInt(info.size(), 10) == "0" ? 0 : 1;
			switch DoctorFixRules.classifyJsonlArtifactAction(name, sizeInt) {
				case ArtifactRemove(reason):
					final rmErr = OsPkg.remove(path);
					if (rmErr != null) {
						writeStdout('  Error removing ${path}: ${rmErr.text()}\n');
						counts.errors++;
					} else {
						writeStdout('  Removed: ${path} (${reason})\n');
						counts.removed++;
					}
				case ArtifactSkip(reason):
					if (name == "interactions.jsonl")
						writeStdout('  Skip (${reason}): ${path}\n');
					else
						writeStdout('  Skip (needs review): ${path} (${reason})\n');
					counts.skipped++;
				case ArtifactIgnore:
			}
		}
	}

	static function cleanSqliteArtifacts(beadsDir:String, counts:{removed:Int, skipped:Int, errors:Int}, writeStdout:String->Void):Void {
		if (InitRunner.refuseSymlink(beadsDir) != null)
			return;
		final readRes = OsPkg.readDir(beadsDir);
		if (readRes.value2 != null)
			return;
		final entries = readRes.value1;
		for (i in 0...entries.length) {
			final entry = entries[i];
			final name = entry.name();
			if (!DoctorFixRules.isSafeDirectChildName(name))
				continue;
			final path = FilepathPkg.join(beadsDir, name);
			final lstat = OsPkg.lstat(path);
			final info = lstat.value1;
			if (lstat.value2 != null || info == null || info.mode().isSymlink())
				continue;
			switch DoctorFixRules.classifySqliteCleanAction(name, info.isDir()) {
				case ArtifactRemove(reason):
					final rmErr = OsPkg.remove(path);
					if (rmErr != null) {
						writeStdout('  Error removing ${path}: ${rmErr.text()}\n');
						counts.errors++;
					} else {
						writeStdout('  Removed: ${path} (${reason})\n');
						counts.removed++;
					}
				case ArtifactSkip(reason):
					writeStdout('  Skip (${reason}): ${path}\n');
					counts.skipped++;
				case ArtifactIgnore:
			}
		}
	}

	static function cleanCruftBeadsDirFiles(beadsDir:String, counts:{removed:Int, skipped:Int, errors:Int}, writeStdout:String->Void):Void {
		if (InitRunner.refuseSymlink(beadsDir) != null) {
			counts.errors++;
			return;
		}
		final readRes = OsPkg.readDir(beadsDir);
		if (readRes.value2 != null) {
			counts.errors++;
			return;
		}
		final entries = readRes.value1;
		var hasRedirect = false;
		for (i in 0...entries.length) {
			if (entries[i].name() == "redirect") {
				hasRedirect = true;
				break;
			}
		}
		for (i in 0...entries.length) {
			final entry = entries[i];
			final name = entry.name();
			if (DoctorFixRules.shouldPreserveCruftEntry(name, hasRedirect))
				continue;
			if (!DoctorFixRules.isSafeDirectChildName(name))
				continue;
			final entryPath = FilepathPkg.join(beadsDir, name);
			final relRes = FilepathPkg.rel(beadsDir, entryPath);
			if (relRes.value2 != null || DoctorFixRules.isRelativePathEscape(relRes.value1))
				continue;
			final entryLstat = OsPkg.lstat(entryPath);
			final rmErr = if (entryLstat.value2 == null
				&& entryLstat.value1 != null
				&& !entryLstat.value1.mode().isSymlink()
				&& entryLstat.value1.isDir()) {
				OsPkg.removeAll(entryPath);
			} else {
				OsPkg.remove(entryPath);
			};
			if (rmErr != null) {
				writeStdout('  Error removing ${entryPath}: ${rmErr.text()}\n');
				counts.errors++;
			} else {
				writeStdout('  Removed: ${entryPath} (cruft in redirect-only dir)\n');
				counts.removed++;
			}
		}
	}

	/** Regenerates a missing `.beads/metadata.json` (`fix.FixMissingMetadataJSON`, `fix/metadata_json.go:12-35`). */
	static function fixMissingMetadataJson(absPath:String, writeStdout:String->Void):Null<String> {
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		if (!isExistingDir(beadsDir))
			return 'not a beads workspace: .beads directory not found for ${absPath}';
		final configPath = FilepathPkg.join(beadsDir, "metadata.json");
		if (OsPkg.stat(configPath).value2 == null)
			return null;
		final payload = [
			"{",
			'  "database": "dolt",',
			'  "backend": "dolt",',
			'  "dolt_mode": "server",',
			'  "dolt_database": "beads"',
			"}",
			""
		].join("\n");
		final err = InitRunner.writeMetadataJsonAtomic(beadsDir, payload);
		if (err != null)
			return 'failed to regenerate metadata.json: ${err}';
		writeStdout("  Regenerated metadata.json with default values\n");
		return null;
	}

	/** Append-merges missing required patterns into `.beads/.gitignore` (`doctor.FixGitignore`, `gitignore.go:181-238`). */
	static function fixBeadsGitignore(absPath:String):Null<String> {
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		final dirSymErr = InitRunner.refuseSymlink(beadsDir);
		if (dirSymErr != null)
			return 'ensure .beads/.gitignore: ${dirSymErr}';
		final path = FilepathPkg.join(beadsDir, ".gitignore");
		final symErr = InitRunner.refuseSymlink(path);
		if (symErr != null)
			return 'ensure .beads/.gitignore: ${symErr}';
		final existing = switch DoctorRunner.readBoundedRegularFile(path) {
			case BoundedFileMissing:
				return switch AtomicFileWriter.writeString(path, InitRules.BEADS_GITIGNORE_TEMPLATE, MODE_0600) {
					case AtomicWritten: null;
					case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): msg;
				};
			case BoundedFileError(err):
				return 'read .beads/.gitignore: ${err}';
			case BoundedFileContent(text):
				text;
		};
		final missing = DoctorFixRules.missingBeadsGitignorePatterns(existing);
		if (missing.length == 0)
			return null;
		final buf = new StringBuf();
		buf.add(existing);
		if (existing.length > 0 && !StringTools.endsWith(existing, "\n"))
			buf.add("\n");
		buf.add("\n# Added by bd (missing required patterns)\n");
		for (pattern in missing) {
			buf.add(pattern);
			buf.add("\n");
		}
		return switch AtomicFileWriter.writeString(path, buf.toString(), MODE_0600) {
			case AtomicWritten: null;
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): 'ensure .beads/.gitignore: ${msg}';
		};
	}

	/** Ensures project-root `.gitignore` (or `.git/info/exclude` for stealth repos). */
	static function fixProjectGitignore(absPath:String):Null<String> {
		if (DoctorRunner.isStealthRepo(absPath)) {
			final err = InitRunner.setupStealthExclude(absPath);
			if (err != null)
				return err;
			return InitRunner.removeBeadsProjectGitignoreSection(absPath);
		}
		return InitRunner.ensureProjectGitignore(absPath);
	}

	/** Repairs `.beads/` and database permissions, skipping symlinks (`fix.Permissions`, `fix/permissions.go:12-84`). */
	static function fixPermissions(absPath:String):Null<String> {
		final resolved = DoctorRunner.resolveBeadsDirForRepo(absPath);
		if (!isExistingDir(resolved))
			return 'not a beads workspace: .beads directory not found for ${absPath}';
		var targetDir = FilepathPkg.join(absPath, ".beads");
		var lstatRes = OsPkg.lstat(targetDir);
		if (lstatRes.value2 != null) {
			if (!OsPkg.isNotExist(lstatRes.value2))
				return 'failed to stat .beads directory: ${lstatRes.value2.text()}';
			targetDir = resolved;
			lstatRes = OsPkg.lstat(targetDir);
			if (lstatRes.value2 != null || lstatRes.value1 == null)
				return 'failed to stat .beads directory: ${lstatRes.value2 != null ? lstatRes.value2.text() : targetDir}';
		}
		final dirInfo = lstatRes.value1;
		if (dirInfo == null || dirInfo.mode().isSymlink())
			return null;
		if (dirInfo.mode().perm().toString() != "-rwx------") {
			final err = OsPkg.chmod(targetDir, FsPkg.fileMode(MODE_0700));
			if (err != null)
				return 'failed to fix .beads directory permissions: ${err.text()}';
		}

		final dbPath = switch readMetadataFields(resolved) {
			case MetadataFields(fields): ConfigProbes.doltDirectory(resolved, fields);
			case _: FilepathPkg.join(resolved, "dolt");
		};
		final dbLstat = OsPkg.lstat(dbPath);
		if (dbLstat.value2 != null) {
			if (OsPkg.isNotExist(dbLstat.value2))
				return null;
			return 'failed to stat database path: ${dbLstat.value2.text()}';
		}
		final dbInfo = dbLstat.value1;
		if (dbInfo == null)
			return null;
		if (dbInfo.mode().isSymlink())
			return 'refusing to fix permissions on symlinked database path: ${dbPath}';

		final beadsReal = FilepathPkg.evalSymlinks(resolved);
		if (beadsReal.value2 != null)
			return 'failed to resolve .beads directory path: ${beadsReal.value2.message}';
		final dbReal = FilepathPkg.evalSymlinks(dbPath);
		if (dbReal.value2 != null)
			return 'failed to resolve database path: ${dbReal.value2.message}';
		final relRes = FilepathPkg.rel(beadsReal.value1, dbReal.value1);
		if (relRes.value2 != null || !DoctorRules.isStrictChildRelativePath(relRes.value1))
			return 'refusing to fix permissions on database path outside .beads directory: ${dbPath}';

		if (dbInfo.isDir()) {
			if (dbInfo.mode().perm().toString() != "-rwx------") {
				final err = OsPkg.chmod(dbReal.value1, FsPkg.fileMode(MODE_0700));
				if (err != null)
					return 'failed to fix database directory permissions: ${err.text()}';
			}
		} else {
			if (dbInfo.mode().perm().toString() != "-rw-------") {
				final err = OsPkg.chmod(dbReal.value1, FsPkg.fileMode(MODE_0600));
				if (err != null)
					return 'failed to fix database permissions: ${err.text()}';
			}
		}
		return null;
	}

	/** Removes stale lock files in `.beads/` (`fix.StaleLockFiles`, `fix/locks.go:15-86`). Never touches `.dolt/`. */
	static function fixStaleLockFiles(absPath:String, writeStdout:String->Void):Null<String> {
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		if (!isExistingDir(beadsDir))
			return null;
		final removed = new Array<String>();
		final errors = new Array<String>();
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
				if (!DoctorFixRules.isStaleLockAgeSeconds(name, ageSec))
					continue;
				final lockPath = FilepathPkg.join(beadsDir, name);
				final symErr = InitRunner.refuseSymlink(lockPath);
				if (symErr != null) {
					errors.push('${name}: ${symErr}');
					continue;
				}
				final rmErr = OsPkg.remove(lockPath);
				if (rmErr != null)
					errors.push('${name}: ${rmErr.text()}');
				else
					removed.push(name);
			}
		}
		if (removed.length > 0)
			writeStdout('  Removed stale lock files: ${removed.join(", ")}\n');
		if (errors.length > 0)
			return 'failed to remove some lock files: ${errors.join("; ")}';
		return null;
	}

	/** Untracks a runtime file from git index while keeping the local copy (`git rm --cached --`). */
	static function fixGitUntrackFile(absPath:String, filePath:String, label:String):Null<String> {
		final lsCmd = ExecPkg.command("git", "ls-files", "--", filePath);
		lsCmd.dir = absPath;
		final lsRes = lsCmd.output();
		if (lsRes.value2 != null)
			return null;
		if (goTrimSpace(BytesPkg.newBuffer(lsRes.value1).stringValue()) == "")
			return null;
		final rmCmd = ExecPkg.command("git", "rm", "--cached", "--", filePath);
		rmCmd.dir = absPath;
		final rmErr = rmCmd.run();
		if (rmErr != null)
			return 'failed to untrack ${label}: ${rmErr.toString()}';
		return null;
	}

	/**
		Removes orphaned dependencies in embedded Dolt, recomputing `is_blocked`
		and emitting `bd_events_journal` rows when enabled. Fails closed with an
		honest error on server-mode workspaces (read-only server transport in this build).
	**/
	static function fixOrphanedDependencies(absPath:String, verbose:Bool, writeStdout:String->Void):Null<String> {
		final target = switch resolveFixTarget(absPath) {
			case FixTargetNoWorkspace(path):
				return 'not a beads workspace: .beads directory not found for ${path}';
			case FixTargetServerUnsupported(db):
				return
					'SQL repair of Orphaned Dependencies on server-mode database \'${db}\' is not available in this build (read-only server transport); run \'bd repair-deps\' or apply against the Dolt server directly';
			case FixTargetEmbedded(beadsDir, database):
				{beadsDir: beadsDir, database: database};
		};
		return switch EmbeddedWriteAccess.runTx(target.beadsDir, target.database, tx -> {
			final orphans = new Array<{
				depTable:String,
				issueId:String,
				dependsOnId:String,
				depType:String,
				metadata:String
			}>();
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final sql = 'SELECT issue_id, ${DEP_TARGET_EXPR} AS depends_on_id, type, COALESCE(metadata, \'\') FROM ${depTable} '
					+ 'WHERE ${DEP_TARGET_EXPR} NOT LIKE \'external:%\' '
					+ 'AND NOT EXISTS (SELECT 1 FROM issues i WHERE i.id = ${DEP_TARGET_EXPR}) '
					+ 'AND NOT EXISTS (SELECT 1 FROM wisps w WHERE w.id = ${DEP_TARGET_EXPR})';
				final q = tx.queryNative(sql);
				if (q.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
						continue;
					return TxAbort(StorageError, 'failed to query orphaned dependencies: ${q.error.text()}');
				}
				final rows = q.rows;
				while (rows.next()) {
					final iid = new NullString();
					final did = new NullString();
					final dt = new NullString();
					final meta = new NullString();
					if (rows.scanNative(iid, did, dt, meta) == null && iid.valid && did.valid)
						orphans.push({
							depTable: depTable,
							issueId: iid.string,
							dependsOnId: did.string,
							depType: dt.valid ? dt.string : "",
							metadata: meta.valid ? meta.string : ""
						});
				}
				rows.closeNative();
			}
			if (orphans.length == 0) {
				writeStdout("  No orphaned dependencies to fix\n");
				return TxCommit(0, null);
			}
			final affected = switch collectAffectedForDepRemovalsInTx(tx, orphans) {
				case Failure(msg):
					return TxAbort(StorageError, 'failed to compute affected is_blocked rows: ${msg}');
				case Success(ids):
					ids;
			};
			final journalOn = SqlDeleteWriter.isEventsJournalEnabled(target.beadsDir);
			final beforeBlocked = journalOn ? SqlDeleteWriter.captureBlockedSnapshotInTx(tx,
				affected) : {issues: new Map<String, Bool>(), wisps: new Map<String, Bool>()};
			final showIndividual = verbose || orphans.length < 20;
			var removed = 0;
			for (o in orphans) {
				final del = tx.execNative('DELETE FROM ${o.depTable} WHERE issue_id = ? AND ${DEP_TARGET_EXPR} = ? AND type = ?', o.issueId, o.dependsOnId,
					o.depType);
				if (del.error != null) {
					writeStdout('  Warning: failed to remove ${o.issueId}→${o.dependsOnId}: ${del.error.text()}\n');
				} else {
					removed++;
					if (o.depTable == "dependencies")
						tx.markDirty("dependencies");
					if (journalOn) {
						final jErr = SqlDeleteWriter.recordDepEventJournalInTx(tx, "dep_remove", o.issueId, o.depType, o.dependsOnId, o.metadata);
						if (jErr != null)
							return TxAbort(StorageError, jErr);
					}
					if (showIndividual)
						writeStdout('  Removed orphaned dependency: ${o.issueId}→${o.dependsOnId}\n');
				}
			}
			if (removed > 0 && (affected.issueIds.length > 0 || affected.wispIds.length > 0)) {
				switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
					case BlockedUpdateError(message):
						return TxAbort(StorageError, 'failed to recompute is_blocked after removing orphaned dependencies: ${message}');
					case BlockedUpdated(issuesChanged):
						if (issuesChanged) tx.markDirty("issues");
				}
				if (journalOn) {
					final jErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
					if (jErr != null)
						return TxAbort(StorageError, jErr);
				}
			}
			writeStdout('  Fixed ${removed} orphaned dependency reference(s)\n');
			var commitMsg:Null<String> = null;
			if (removed > 0)
				commitMsg = "doctor: remove orphaned dependencies";
			return TxCommit(removed, commitMsg);
		}, "") {
			case Success(_): null;
			case Failure(msg): msg;
		};
	}

	/** Removes stale `issues` rows whose IDs exist canonically in `wisps`. */
	static function fixCrossTableDuplicates(absPath:String, verbose:Bool, writeStdout:String->Void):Null<String> {
		final target = switch resolveFixTarget(absPath) {
			case FixTargetNoWorkspace(path):
				return 'not a beads workspace: .beads directory not found for ${path}';
			case FixTargetServerUnsupported(db):
				return 'SQL repair of Cross-Table Duplicates on server-mode database \'${db}\' is not available in this build (read-only server transport)';
			case FixTargetEmbedded(beadsDir, database):
				{beadsDir: beadsDir, database: database};
		};
		return switch EmbeddedWriteAccess.runTx(target.beadsDir, target.database, tx -> {
			final q = tx.queryNative("SELECT id FROM issues WHERE id IN (SELECT id FROM wisps)");
			if (q.error != null) {
				if (isTableNotExist(q.error)) {
					writeStdout("  No cross-table duplicates to fix\n");
					return TxCommit(0, null);
				}
				return TxAbort(StorageError, 'failed to query cross-table duplicates: ${q.error.text()}');
			}
			final dupIds = new Array<String>();
			while (q.rows.next()) {
				final id = go.NativePointer.of("");
				if (q.rows.scan(id) == null)
					dupIds.push(id.get());
			}
			q.rows.closeNative();
			if (dupIds.length == 0) {
				writeStdout("  No cross-table duplicates to fix\n");
				return TxCommit(0, null);
			}
			final showIndividual = verbose || dupIds.length < 20;
			var removed = 0;
			for (id in dupIds) {
				for (childTable in ["labels", "events", "dependencies", "comments"]) {
					final res = tx.execNative('DELETE FROM ${childTable} WHERE issue_id = ?', id);
					if (res.error == null)
						tx.markDirty(childTable);
				}
				final del = tx.execNative("DELETE FROM issues WHERE id = ?", id);
				if (del.error == null) {
					removed++;
					if (showIndividual)
						writeStdout('  Removed stale issues-table copy of ${id} (canonical in wisps)\n');
				}
			}
			if (removed > 0) {
				for (table in ISSUE_DELETE_CASCADE_TABLES)
					tx.markDirty(table);
			}
			writeStdout('  Fixed ${removed} cross-table duplicate(s)\n');
			var commitMsg:Null<String> = null;
			if (removed > 0)
				commitMsg = "doctor: remove stale issues copies of wisps";
			return TxCommit(removed, commitMsg);
		}, "") {
			case Success(_): null;
			case Failure(msg): msg;
		};
	}

	/**
		Removes child→parent blocking anti-pattern edges (only after opt-in guard
		passes), using wildcard-safe prefix comparison and recomputing `is_blocked`.
	**/
	static function fixChildParentDependencies(absPath:String, verbose:Bool, writeStdout:String->Void):Null<String> {
		final target = switch resolveFixTarget(absPath) {
			case FixTargetNoWorkspace(path):
				return 'not a beads workspace: .beads directory not found for ${path}';
			case FixTargetServerUnsupported(db):
				return 'SQL repair of Child-Parent Dependencies on server-mode database \'${db}\' is not available in this build (read-only server transport)';
			case FixTargetEmbedded(beadsDir, database):
				{beadsDir: beadsDir, database: database};
		};
		return switch EmbeddedWriteAccess.runTx(target.beadsDir, target.database, tx -> {
			final bad = new Array<{
				depTable:String,
				issueId:String,
				dependsOnId:String,
				depType:String,
				metadata:String
			}>();
			final prefixPred = DoctorRules.childParentPrefixSqlPredicate("issue_id", DEP_TARGET_EXPR);
			for (depTable in ["dependencies", "wisp_dependencies"]) {
				final sql = 'SELECT issue_id, ${DEP_TARGET_EXPR} AS depends_on_id, type, COALESCE(metadata, \'\') FROM ${depTable} '
					+ 'WHERE ${prefixPred} '
					+ 'AND type IN (\'blocks\', \'conditional-blocks\', \'waits-for\')';
				final q = tx.queryNative(sql);
				if (q.error != null) {
					if (depTable == "wisp_dependencies" && isTableNotExist(q.error))
						continue;
					return TxAbort(StorageError, 'failed to query child-parent dependencies: ${q.error.text()}');
				}
				while (q.rows.next()) {
					final iid = new NullString();
					final did = new NullString();
					final dt = new NullString();
					final meta = new NullString();
					if (q.rows.scanNative(iid, did, dt, meta) == null && iid.valid && did.valid && dt.valid)
						bad.push({
							depTable: depTable,
							issueId: iid.string,
							dependsOnId: did.string,
							depType: dt.string,
							metadata: meta.valid ? meta.string : ""
						});
				}
				q.rows.closeNative();
			}
			if (bad.length == 0) {
				writeStdout("  No child→parent dependencies to fix\n");
				return TxCommit(0, null);
			}
			final affected = switch collectAffectedForDepRemovalsInTx(tx, bad) {
				case Failure(msg):
					return TxAbort(StorageError, 'failed to compute affected is_blocked rows: ${msg}');
				case Success(ids):
					ids;
			};
			final journalOn = SqlDeleteWriter.isEventsJournalEnabled(target.beadsDir);
			final beforeBlocked = journalOn ? SqlDeleteWriter.captureBlockedSnapshotInTx(tx,
				affected) : {issues: new Map<String, Bool>(), wisps: new Map<String, Bool>()};
			final showIndividual = verbose || bad.length < 20;
			var removed = 0;
			for (d in bad) {
				final del = tx.execNative('DELETE FROM ${d.depTable} WHERE issue_id = ? AND ${DEP_TARGET_EXPR} = ? AND type = ?', d.issueId, d.dependsOnId,
					d.depType);
				if (del.error == null) {
					removed++;
					if (d.depTable == "dependencies")
						tx.markDirty("dependencies");
					if (journalOn) {
						final jErr = SqlDeleteWriter.recordDepEventJournalInTx(tx, "dep_remove", d.issueId, d.depType, d.dependsOnId, d.metadata);
						if (jErr != null)
							return TxAbort(StorageError, jErr);
					}
					if (showIndividual)
						writeStdout('  Removed child→parent dependency: ${d.issueId}→${d.dependsOnId}\n');
				}
			}
			if (removed > 0 && (affected.issueIds.length > 0 || affected.wispIds.length > 0)) {
				switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
					case BlockedUpdateError(message):
						return TxAbort(StorageError, 'failed to recompute is_blocked after removing child-parent dependencies: ${message}');
					case BlockedUpdated(issuesChanged):
						if (issuesChanged) tx.markDirty("issues");
				}
				if (journalOn) {
					final jErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
					if (jErr != null)
						return TxAbort(StorageError, jErr);
				}
			}
			writeStdout('  Fixed ${removed} child→parent dependency anti-pattern(s)\n');
			var commitMsg:Null<String> = null;
			if (removed > 0)
				commitMsg = "doctor: remove child-parent dependency anti-patterns";
			return TxCommit(removed, commitMsg);
		}, "") {
			case Success(_): null;
			case Failure(msg): msg;
		};
	}

	/** Full `is_blocked` recompute pinned last by `orderDoctorFixes` (`fix.RecomputeBlocked`, `fix/blocked.go`). */
	static function fixRecomputeBlocked(absPath:String, writeStdout:String->Void):Null<String> {
		final target = switch resolveFixTarget(absPath) {
			case FixTargetNoWorkspace(path):
				return 'not a beads workspace: .beads directory not found for ${path}';
			case FixTargetServerUnsupported(db):
				return
					'SQL repair of Blocked State on server-mode database \'${db}\' is not available in this build (read-only server transport); run \'bd recompute-blocked\' or apply against the Dolt server directly';
			case FixTargetEmbedded(beadsDir, database):
				{beadsDir: beadsDir, database: database};
		};
		return switch EmbeddedWriteAccess.runTx(target.beadsDir, target.database, tx -> {
			final issueIds = loadAllIdsInTx(tx, "issues", false);
			if (issueIds == null)
				return TxAbort(StorageError, "failed to list issues for is_blocked recompute");
			final wispIds = loadAllIdsInTx(tx, "wisps", true);
			final affected:AffectedBlockedIds = {issueIds: issueIds, wispIds: wispIds != null ? wispIds : []};
			final journalOn = SqlDeleteWriter.isEventsJournalEnabled(target.beadsDir);
			final beforeBlocked = journalOn ? SqlDeleteWriter.captureBlockedSnapshotInTx(tx,
				affected) : {issues: new Map<String, Bool>(), wisps: new Map<String, Bool>()};
			switch SqlBlockedState.recomputeIsBlockedInTx(tx, affected) {
				case BlockedUpdateError(message):
					return TxAbort(StorageError, 'failed to recompute is_blocked: ${message}');
				case BlockedUpdated(issuesChanged):
					if (journalOn) {
						final jErr = SqlDeleteWriter.recordBlockedJournalChangesInTx(tx, beforeBlocked, affected);
						if (jErr != null)
							return TxAbort(StorageError, jErr);
					}
					if (issuesChanged) {
						tx.markDirty("issues");
						writeStdout("  Recomputed is_blocked flags across issues and wisps\n");
						return TxCommit(true, "doctor: recompute is_blocked for all issues");
					}
					writeStdout("  is_blocked already consistent — nothing to fix\n");
					return TxCommit(false, null);
			}
		}, "") {
			case Success(_): null;
			case Failure(msg): msg;
		};
	}

	/** Collects the deduplicated union of `AffectedBlockedIds` across a batch of removed dependency edges. */
	static function collectAffectedForDepRemovalsInTx(tx:UnitOfWorkTx, edges:Array<{
		depTable:String,
		issueId:String,
		dependsOnId:String,
		depType:String,
		metadata:String
	}>):StoreResult<AffectedBlockedIds> {
		final issueSeen = new Map<String, Bool>();
		final wispSeen = new Map<String, Bool>();
		final issueIds = new Array<String>();
		final wispIds = new Array<String>();
		for (edge in edges) {
			final srcIsWisp = edge.depTable == "wisp_dependencies";
			switch SqlBlockedState.affectedByDepChangeInTx(tx, edge.issueId, srcIsWisp, edge.dependsOnId, edge.depType) {
				case AffectedError(message):
					return Failure(message);
				case AffectedFound(found):
					for (id in found.issueIds) {
						if (!issueSeen.exists(id)) {
							issueSeen.set(id, true);
							issueIds.push(id);
						}
					}
					for (id in found.wispIds) {
						if (!wispSeen.exists(id)) {
							wispSeen.set(id, true);
							wispIds.push(id);
						}
					}
			}
		}
		return Success({issueIds: issueIds, wispIds: wispIds});
	}

	static function loadAllIdsInTx(tx:UnitOfWorkTx, table:String, ignoreMissing:Bool):Null<Array<String>> {
		final q = tx.queryNative('SELECT id FROM ${table}');
		if (q.error != null) {
			if (ignoreMissing && isTableNotExist(q.error))
				return [];
			return null;
		}
		final ids = new Array<String>();
		while (q.rows.next()) {
			final id = go.NativePointer.of("");
			if (q.rows.scan(id) == null)
				ids.push(id.get());
		}
		q.rows.closeNative();
		return ids;
	}

	/** Classifies `absPath` into embedded writable Dolt, read-only server mode, or missing workspace. */
	static function resolveFixTarget(absPath:String):SqlFixTarget {
		final beadsDir = DoctorRunner.resolveBeadsDirForRepo(absPath);
		if (!isExistingDir(beadsDir))
			return FixTargetNoWorkspace(absPath);
		final fields = switch readConfigFile(beadsDir) {
			case ConfigFileFields(decoded): decoded;
			case ConfigFileAbsent | ConfigFileUnreadable: new Map<String, String>();
		};
		var dbName = environmentValue("BEADS_DOLT_SERVER_DATABASE");
		if (dbName == "") {
			final configured = fields.get("dolt_database");
			dbName = configured != null && configured != "" ? configured : "beads";
		}
		final cfg = LayeredConfig.forWorkspace(beadsDir);
		if (doltServerMode(fields, cfg) || cfg.sharedServerMode())
			return FixTargetServerUnsupported(dbName);
		return FixTargetEmbedded(beadsDir, dbName);
	}

	/** Renders one compact `types.Issue` JSON line matching `json.Marshal(p.issue)` for `.beads/pollution-backup.jsonl`. */
	static function renderPollutedIssueJsonLine(issue:IssueListItem):String {
		final fields = ['"id":${Json.stringify(issue.id)}', '"title":${Json.stringify(issue.title)}'];
		inline function opt(key:String, val:String):Void {
			if (val != "")
				fields.push('"${key}":${Json.stringify(val)}');
		}
		opt("description", issue.description);
		opt("design", issue.design);
		opt("acceptance_criteria", issue.acceptanceCriteria);
		opt("notes", issue.notes);
		opt("spec_id", issue.specId);
		opt("status", issue.status);
		fields.push('"priority":${issue.priority.wireValue()}');
		opt("issue_type", issue.issueType);
		opt("assignee", issue.assignee);
		opt("owner", issue.owner);
		switch issue.estimatedMinutes {
			case IntegerAbsent:
			case IntegerPresent(value):
				fields.push('"estimated_minutes":${value.wireValue()}');
		}
		fields.push('"created_at":${Json.stringify(issue.createdAt != "" ? issue.createdAt : "0001-01-01T00:00:00Z")}');
		opt("created_by", issue.createdBy);
		fields.push('"updated_at":${Json.stringify(issue.updatedAt != "" ? issue.updatedAt : "0001-01-01T00:00:00Z")}');
		opt("started_at", issue.startedAt);
		opt("closed_at", issue.closedAt);
		opt("close_reason", issue.closeReason);
		opt("closed_by_session", issue.closedBySession);
		opt("due_at", issue.dueAt);
		opt("defer_until", issue.deferUntil);
		if (issue.externalRef != null)
			fields.push('"external_ref":${Json.stringify(issue.externalRef)}');
		opt("source_system", issue.sourceSystem);
		if (!issue.metadata.isAbsent())
			fields.push('"metadata":${issue.metadata.wireValue()}');
		if (issue.labels.length > 0)
			fields.push('"labels":[${[for (l in issue.labels) Json.stringify(l)].join(",")}]');
		opt("wisp_type", issue.wispType);
		opt("mol_type", issue.moleculeType);
		return escapeJsonHtml('{${fields.join(",")}}');
	}

	static function isExistingDir(path:String):Bool {
		final stat = OsPkg.stat(path);
		final info = stat.value1;
		return stat.value2 == null && info != null && info.isDir();
	}
}
