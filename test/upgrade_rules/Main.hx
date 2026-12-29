import beadshx.cli.InfoChanges;
import beadshx.cli.InfoChanges.VersionChange;
import beadshx.cli.UpgradeView.renderUpgradeAckHuman;
import beadshx.cli.UpgradeView.renderUpgradeAckJson;
import beadshx.cli.UpgradeView.renderUpgradeErrorWithHintJson;
import beadshx.cli.UpgradeView.renderUpgradeReviewHuman;
import beadshx.cli.UpgradeView.renderUpgradeReviewJson;
import beadshx.cli.UpgradeView.renderUpgradeStatusHuman;
import beadshx.cli.UpgradeView.renderUpgradeStatusJson;
import beadshx.cli.UpgradeView.upgradeAckHelp;
import beadshx.cli.UpgradeView.upgradeGroupHelp;
import beadshx.cli.UpgradeView.upgradeReviewHelp;
import beadshx.cli.UpgradeView.upgradeStatusHelp;
import beadshx.store.WriteTransportAccess;
import beadshx.store.WriteTransportAccess.WriteTransportMode;
import beadshx.workspace.VersionTrackingRules.LOCAL_VERSION_FILE;
import beadshx.workspace.VersionTrackingRules.METADATA_KEY_VERSION;
import beadshx.workspace.VersionTrackingRules.METADATA_KEY_VERSION_MAX;
import beadshx.workspace.VersionTrackingRules.UpgradeSessionState;
import beadshx.workspace.VersionTrackingRules.compareDottedVersions;
import beadshx.workspace.VersionTrackingRules.detectLocalVersionUpgrade;
import beadshx.workspace.VersionTrackingRules.getVersionsSince;
import beadshx.workspace.VersionTrackingRules.planVersionReconcile;
import beadshx.workspace.VersionTrackingRules.renderUpgradeNotification;
import beadshx.workspace.VersionTrackingRules.updateMetadataJsonForAck;
import beadshx.workspace.VersionTrackingRules.validateReconcileVersion;

/**
	Pure target-neutral `--interp` contract suite for `VersionTrackingRules.hx`
	and `UpgradeView.hx` (`beadshx-m12-03`).

	Pins upstream `internal/workapi/versionreconcile.go`,
	`internal/workapi/versionreconcile_test.go`, `cmd/bd/doctor/version.go`,
	`cmd/bd/version_tracking.go`, `cmd/bd/version_tracking_test.go`, and
	`cmd/bd/upgrade.go` without any `@:goNative` imports.
**/
class Main {
	static var assertions:Int = 0;

	static function main():Void {
		constantsContracts();
		compareDottedVersionsContracts();
		validateReconcileVersionContracts();
		planVersionReconcileContracts();
		serverAndProxiedReconcileContracts();
		detectLocalVersionUpgradeContracts();
		getVersionsSinceContracts();
		notificationAndSessionStateContracts();
		metadataAckUpdateContracts();
		upgradeHelpContracts();
		upgradeStatusViewContracts();
		upgradeReviewViewContracts();
		upgradeAckViewContracts();
		Sys.println('upgrade_rules Haxe contracts: PASS (${assertions} assertions)');
	}

	static function constantsContracts():Void {
		equal(LOCAL_VERSION_FILE, ".local_version", "local version filename");
		equal(METADATA_KEY_VERSION, "bd_version", "bd_version key");
		equal(METADATA_KEY_VERSION_MAX, "bd_version_max", "bd_version_max key");
	}

	static function compareDottedVersionsContracts():Void {
		// Basic semantic ordering.
		equal(compareDottedVersions("1.2.1", "1.2.1"), 0, "equal versions");
		equal(compareDottedVersions("1.2.1", "1.1.2"), 1, "minor upgrade");
		equal(compareDottedVersions("1.1.2", "1.2.1"), -1, "minor downgrade");
		equal(compareDottedVersions("1.2.1", "1.10.0"), -1, "numeric minor compare 2 < 10");
		equal(compareDottedVersions("1.10.0", "1.2.1"), 1, "numeric minor compare 10 > 2");
		equal(compareDottedVersions("0.56.0", "0.55.9"), 1, "0.56.0 > 0.55.9");
		equal(compareDottedVersions("2.0.0", "1.99.99"), 1, "major bump beats high minor/patch");
		equal(compareDottedVersions("1.2.1", "99.99.99"), -1, "downgrade vs 99.99.99");

		// Prereleases compare equal to their release counterpart (versionreconcile.go:108).
		equal(compareDottedVersions("1.2.0", "1.2.0-rc1"), 0, "1.2.0 == 1.2.0-rc1");
		equal(compareDottedVersions("1.2.0-rc1", "1.2.0"), 0, "1.2.0-rc1 == 1.2.0");
		equal(compareDottedVersions("1.2.0-rc1", "1.2.0-rc2"), 0, "1.2.0-rc1 == 1.2.0-rc2");
		// Dotted prerelease suffix splits into a 4th numeric component matching Go's strings.Split + fmt.Sscanf.
		equal(compareDottedVersions("1.1.0", "1.1.0-rc.2"), -1, "1.1.0 < 1.1.0-rc.2 under dotted split");
		equal(compareDottedVersions("1.1.0-rc.2", "1.1.0"), 1, "1.1.0-rc.2 > 1.1.0 under dotted split");
		equal(compareDottedVersions("1.2.1-beta", "1.2.0"), 1, "1.2.1-beta > 1.2.0");
		equal(compareDottedVersions("1.1.0-rc.1", "1.1.2"), -1, "1.1.0-rc.1 < 1.1.2");

		// Unequal segment counts (missing components read as 0).
		equal(compareDottedVersions("1.4", "1.4.0"), 0, "1.4 == 1.4.0");
		equal(compareDottedVersions("1.4.0", "1.4"), 0, "1.4.0 == 1.4");
		equal(compareDottedVersions("1.4.0", "1.4.0.0"), 0, "1.4.0 == 1.4.0.0");
		equal(compareDottedVersions("1.4.0.1", "1.4.0"), 1, "1.4.0.1 > 1.4.0");
		equal(compareDottedVersions("1", "1.0.0"), 0, "1 == 1.0.0");
		equal(compareDottedVersions("2", "1.9.9"), 1, "2 > 1.9.9");

		// Non-numeric, empty, whitespace, and signed tokens match fmt.Sscanf("%d").
		equal(compareDottedVersions("", ""), 0, "empty == empty");
		equal(compareDottedVersions("", "0.0.0"), 0, "empty == 0.0.0");
		equal(compareDottedVersions("unknown", "0"), 0, "unknown == 0");
		equal(compareDottedVersions("1.4.0", "unknown"), 1, "1.4.0 > unknown");
		equal(compareDottedVersions("unknown", "1.4.0"), -1, "unknown < 1.4.0");
		equal(compareDottedVersions(" 1. 2. 3alpha", "1.2.3"), 0, "leading whitespace and trailing alpha");
		equal(compareDottedVersions("+1.2.0", "1.2.0"), 0, "leading plus sign");
		equal(compareDottedVersions("1.foo.2", "1.0.2"), 0, "non-numeric middle segment as 0");
		equal(compareDottedVersions("1.-1.0", "1.0.0"), -1, "negative segment parses signed");
		equal(compareDottedVersions("v1.2.1", "0.2.1"), 0, "v-prefix first segment parses as 0 like Sscanf");
		equal(compareDottedVersions("v1.2.1", "0.0.0"), 1, "v-prefix remaining numeric segments still compare");
	}

	static function validateReconcileVersionContracts():Void {
		equal(validateReconcileVersion("1.2.1"), null, "valid release");
		equal(validateReconcileVersion("1.4.0-rc1"), null, "valid prerelease");
		equal(validateReconcileVersion("0.56.0"), null, "valid legacy release");
		equal(validateReconcileVersion(""), "validation failed: cli version must not be empty", "empty rejected");
		equal(validateReconcileVersion("   "), "validation failed: cli version must not be empty", "spaces rejected");
		equal(validateReconcileVersion("\t\r\n "), "validation failed: cli version must not be empty", "whitespace rejected");
	}

	static function planVersionReconcileContracts():Void {
		// 1. Fresh workspace with no markers records both.
		final fresh = planVersionReconcile("1.2.0", "", "");
		equal(fresh.validationError, null, "fresh no error");
		equal(fresh.noOp, false, "fresh not noop");
		equal(fresh.downgrade, false, "fresh not downgrade");
		equal(fresh.migrated, true, "fresh migrated");
		equal(fresh.previous, "", "fresh previous");
		equal(fresh.current, "1.2.0", "fresh current");
		equal(fresh.recordVersion, true, "fresh recordVersion");
		equal(fresh.recordHighWaterMark, true, "fresh recordHighWaterMark");

		// 2. Same version again is a no-op.
		final same = planVersionReconcile("1.2.0", "1.2.0", "1.2.0");
		equal(same.validationError, null, "same no error");
		equal(same.noOp, true, "same noop");
		equal(same.downgrade, false, "same not downgrade");
		equal(same.migrated, false, "same not migrated");
		equal(same.previous, "1.2.0", "same previous");
		equal(same.current, "1.2.0", "same current");
		equal(same.recordVersion, false, "same recordVersion false");
		equal(same.recordHighWaterMark, false, "same recordHighWaterMark false");

		// 2b. Exact match short-circuits FIRST even when highWaterMark is higher.
		final exactShortCircuit = planVersionReconcile("1.2.0", "1.2.0", "2.0.0");
		equal(exactShortCircuit.noOp, true, "exact match short-circuits before mark check");
		equal(exactShortCircuit.downgrade, false, "exact match not downgrade");
		equal(exactShortCircuit.recordVersion, false, "exact match writes no version");
		equal(exactShortCircuit.recordHighWaterMark, false, "exact match writes no mark");

		// 3. Upgrade advances both markers.
		final upgrade = planVersionReconcile("1.3.0", "1.2.0", "1.2.0");
		equal(upgrade.noOp, false, "upgrade not noop");
		equal(upgrade.downgrade, false, "upgrade not downgrade");
		equal(upgrade.migrated, true, "upgrade migrated");
		equal(upgrade.previous, "1.2.0", "upgrade previous");
		equal(upgrade.current, "1.3.0", "upgrade current");
		equal(upgrade.recordVersion, true, "upgrade recordVersion");
		equal(upgrade.recordHighWaterMark, true, "upgrade recordHighWaterMark");

		// 4. Downgrade by recorded marker is refused with zero writes.
		final downRecorded = planVersionReconcile("1.2.0", "1.3.0", "1.3.0");
		equal(downRecorded.noOp, false, "downRecorded not noop");
		equal(downRecorded.downgrade, true, "downRecorded downgrade");
		equal(downRecorded.migrated, false, "downRecorded not migrated");
		equal(downRecorded.previous, "1.3.0", "downRecorded previous");
		equal(downRecorded.current, "1.3.0", "downRecorded current unchanged");
		equal(downRecorded.recordVersion, false, "downRecorded writes nothing");
		equal(downRecorded.recordHighWaterMark, false, "downRecorded writes no mark");

		// 5. Downgrade by high-water mark is refused even when recorded < cliVersion!
		final downMark = planVersionReconcile("1.3.0", "1.2.0", "1.4.0");
		equal(downMark.noOp, false, "downMark not noop");
		equal(downMark.downgrade, true, "downMark downgrade");
		equal(downMark.migrated, false, "downMark not migrated");
		equal(downMark.previous, "1.2.0", "downMark previous");
		equal(downMark.current, "1.2.0", "downMark current unchanged");
		equal(downMark.recordVersion, false, "downMark writes no version");
		equal(downMark.recordHighWaterMark, false, "downMark writes no mark");

		// 5b. Downgrade by high-water mark 2.0.0 when recorded is empty.
		final downMarkEmptyRecorded = planVersionReconcile("1.2.1", "", "2.0.0");
		equal(downMarkEmptyRecorded.downgrade, true, "downMark with empty recorded refused");
		equal(downMarkEmptyRecorded.recordVersion, false, "downMark empty recorded writes no version");
		equal(downMarkEmptyRecorded.recordHighWaterMark, false, "downMark empty recorded writes no mark");

		// 6. Catching up to high-water mark advances recorded only and leaves mark untouched.
		final catchUp = planVersionReconcile("1.4.0", "1.2.0", "1.4.0");
		equal(catchUp.migrated, true, "catchUp migrated");
		equal(catchUp.previous, "1.2.0", "catchUp previous");
		equal(catchUp.current, "1.4.0", "catchUp current");
		equal(catchUp.recordVersion, true, "catchUp recordVersion true");
		equal(catchUp.recordHighWaterMark, false, "catchUp recordHighWaterMark false");

		// 7. Pre-release records over equal release without touching mark.
		final pre = planVersionReconcile("1.4.0-rc1", "1.4.0", "1.4.0");
		equal(pre.migrated, true, "pre migrated");
		equal(pre.downgrade, false, "pre not downgrade");
		equal(pre.current, "1.4.0-rc1", "pre current");
		equal(pre.recordVersion, true, "pre recordVersion true");
		equal(pre.recordHighWaterMark, false, "pre recordHighWaterMark false");

		// 8. Missing component reads as zero and records over equal marker.
		final shortVer = planVersionReconcile("1.4", "1.4.0", "1.4.0");
		equal(shortVer.migrated, true, "shortVer migrated");
		equal(shortVer.current, "1.4", "shortVer current");
		equal(shortVer.recordVersion, true, "shortVer recordVersion true");
		equal(shortVer.recordHighWaterMark, false, "shortVer recordHighWaterMark false");

		// 9. Unparseable marker reads as 0 and is overwritten.
		final unparseable = planVersionReconcile("1.4.0", "unknown", "unknown");
		equal(unparseable.migrated, true, "unparseable migrated");
		equal(unparseable.previous, "unknown", "unparseable previous");
		equal(unparseable.current, "1.4.0", "unparseable current");
		equal(unparseable.recordVersion, true, "unparseable recordVersion true");
		equal(unparseable.recordHighWaterMark, true, "unparseable recordHighWaterMark true");

		// 10. Empty/whitespace cliVersion refuses validation and plans zero writes.
		for (bad in ["", "   "]) {
			final invalid = planVersionReconcile(bad, "1.2.0", "1.2.0");
			assertTrue(invalid.validationError != null, 'blank cliVersion "${bad}" returns validation error');
			equal(invalid.noOp, false, "invalid not noop");
			equal(invalid.downgrade, false, "invalid not downgrade");
			equal(invalid.migrated, false, "invalid not migrated");
			equal(invalid.recordVersion, false, "invalid plans no version write");
			equal(invalid.recordHighWaterMark, false, "invalid plans no mark write");
		}
	}

	static function serverAndProxiedReconcileContracts():Void {
		// 1. Mode routing matches upstream: embedded skips pre-run; direct server and proxied reconcile.
		equal(WriteTransportAccess.classifyMode(false, false), TransportEmbedded, "embedded workspace selects TransportEmbedded");
		equal(WriteTransportAccess.classifyMode(true, false), TransportDirectServer, "direct server selects TransportDirectServer");
		equal(WriteTransportAccess.classifyMode(false, true), TransportProxiedServer, "proxied server selects TransportProxiedServer");
		equal(WriteTransportAccess.classifyMode(true, true), TransportProxiedServer, "proxied takes precedence over serverMode");

		// Helper modeling the pure pre-run reconciliation transition across embedded, direct server, and proxied server.
		final simulatePreRun = function(serverMode:Bool, proxiedServer:Bool, strictReadonly:Bool, previewMode:Bool, lastLocalVersion:String,
				cliVersion:String, dbVersion:String, dbVersionMax:String, ?txDbVersion:String, ?txDbVersionMax:String) {
			final state = new UpgradeSessionState();
			var wroteLocalVersion = false;
			if (!strictReadonly) {
				final signal = detectLocalVersionUpgrade(cliVersion, lastLocalVersion);
				state.applySignal(signal);
				if (!previewMode && signal.shouldWriteLocalVersion)
					wroteLocalVersion = true;
			}

			final mode = WriteTransportAccess.classifyMode(serverMode, proxiedServer);
			final shouldRunReconcile = state.upgraded && !strictReadonly && !previewMode && WriteTransportAccess.usesSqlServer(mode);
			if (!shouldRunReconcile) {
				return {
					mode: mode,
					upgraded: state.upgraded,
					wroteLocalVersion: wroteLocalVersion,
					probed: false,
					openedWriteTx: false,
					downgrade: false,
					migrated: false,
					finalVersion: dbVersion,
					finalHighWaterMark: dbVersionMax
				};
			}

			// Step 1: read-only probe via ServerSession / ProxiedSession.
			final probePlan = planVersionReconcile(cliVersion, dbVersion, dbVersionMax);
			if (probePlan.validationError != null || probePlan.noOp || probePlan.downgrade) {
				return {
					mode: mode,
					upgraded: state.upgraded,
					wroteLocalVersion: wroteLocalVersion,
					probed: true,
					openedWriteTx: false,
					downgrade: probePlan.downgrade,
					migrated: false,
					finalVersion: dbVersion,
					finalHighWaterMark: dbVersionMax
				};
			}

			// Step 2: atomic re-read + re-plan inside ServerWriteSession / ProxiedWriteSession tx.
			var curRecorded = dbVersion;
			if (txDbVersion != null)
				curRecorded = txDbVersion;
			var curMax = dbVersionMax;
			if (txDbVersionMax != null)
				curMax = txDbVersionMax;
			final txPlan = planVersionReconcile(cliVersion, curRecorded, curMax);
			var nextVersion = curRecorded;
			var nextMax = curMax;
			if (txPlan.validationError == null) {
				if (txPlan.recordVersion)
					nextVersion = txPlan.current;
				if (txPlan.recordHighWaterMark)
					nextMax = txPlan.current;
			}
			return {
				mode: mode,
				upgraded: state.upgraded,
				wroteLocalVersion: wroteLocalVersion,
				probed: true,
				openedWriteTx: true,
				downgrade: txPlan.downgrade,
				migrated: txPlan.migrated,
				finalVersion: nextVersion,
				finalHighWaterMark: nextMax
			};
		};

		// 2. Embedded mode never touches local_metadata during pre-run even on a version bump.
		final emb = simulatePreRun(false, false, false, false, "1.1.0", "1.2.1", "1.1.0", "1.1.0");
		equal(emb.mode, TransportEmbedded, "embedded mode");
		equal(emb.upgraded, true, "embedded detects upgrade");
		equal(emb.wroteLocalVersion, true, "embedded updates .local_version");
		equal(emb.probed, false, "embedded skips pre-run DB probe");
		equal(emb.openedWriteTx, false, "embedded skips pre-run DB write");
		equal(emb.finalVersion, "1.1.0", "embedded preserves bd_version");
		equal(emb.finalHighWaterMark, "1.1.0", "embedded preserves bd_version_max");

		// 3. Direct server & proxied server: version bump advances both markers, then next run is a no-op.
		for (isProxied in [false, true]) {
			final label = isProxied ? "proxied" : "server";
			final bump = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "1.1.0", "1.1.0");
			equal(bump.probed, true, '${label} bump probes markers');
			equal(bump.openedWriteTx, true, '${label} bump opens write tx');
			equal(bump.migrated, true, '${label} bump migrated');
			equal(bump.downgrade, false, '${label} bump not downgrade');
			equal(bump.finalVersion, "1.2.1", '${label} bump updates bd_version');
			equal(bump.finalHighWaterMark, "1.2.1", '${label} bump updates bd_version_max');

			// Fresh markers ("", "") on version bump seed both markers.
			final fresh = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "", "");
			equal(fresh.openedWriteTx, true, '${label} fresh bump opens write tx');
			equal(fresh.finalVersion, "1.2.1", '${label} fresh bump sets bd_version');
			equal(fresh.finalHighWaterMark, "1.2.1", '${label} fresh bump sets bd_version_max');

			// Already-current DB short-circuits at read-only probe without opening a write tx.
			final alreadyCurrent = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "1.2.1", "1.2.1");
			equal(alreadyCurrent.probed, true, '${label} already-current probes markers');
			equal(alreadyCurrent.openedWriteTx, false, '${label} already-current skips write tx');
			equal(alreadyCurrent.migrated, false, '${label} already-current not migrated');

			// Catch-up to high-water mark updates bd_version without altering bd_version_max.
			final catchUp = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "1.1.0", "1.2.1");
			equal(catchUp.openedWriteTx, true, '${label} catch-up opens write tx');
			equal(catchUp.finalVersion, "1.2.1", '${label} catch-up updates bd_version');
			equal(catchUp.finalHighWaterMark, "1.2.1", '${label} catch-up preserves bd_version_max');

			// Downgrade refusal by bd_version_max skips write tx and preserves both markers.
			final downMark = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "1.1.0", "2.0.0");
			equal(downMark.probed, true, '${label} downgrade-mark probes markers');
			equal(downMark.openedWriteTx, false, '${label} downgrade-mark skips write tx');
			equal(downMark.downgrade, true, '${label} downgrade-mark flags downgrade');
			equal(downMark.finalVersion, "1.1.0", '${label} downgrade-mark keeps bd_version');
			equal(downMark.finalHighWaterMark, "2.0.0", '${label} downgrade-mark keeps bd_version_max');

			// Downgrade refusal by bd_version skips write tx and preserves both markers.
			final downRecorded = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "1.5.0", "1.5.0");
			equal(downRecorded.openedWriteTx, false, '${label} downgrade-recorded skips write tx');
			equal(downRecorded.downgrade, true, '${label} downgrade-recorded flags downgrade');
			equal(downRecorded.finalVersion, "1.5.0", '${label} downgrade-recorded keeps bd_version');

			// Concurrent peer raising high-water mark before write tx triggers in-tx downgrade refusal with zero writes.
			final raced = simulatePreRun(!isProxied, isProxied, false, false, "1.1.0", "1.2.1", "1.1.0", "1.1.0", "1.1.0", "2.0.0");
			equal(raced.openedWriteTx, true, '${label} raced write tx runs atomic re-check');
			equal(raced.downgrade, true, '${label} raced in-tx re-check refuses downgrade');
			equal(raced.migrated, false, '${label} raced in-tx re-check does not migrate');
			equal(raced.finalVersion, "1.1.0", '${label} raced in-tx keeps bd_version');
			equal(raced.finalHighWaterMark, "2.0.0", '${label} raced in-tx preserves peer bd_version_max');

			// Strict --readonly skips both .local_version write and DB reconciliation.
			final ro = simulatePreRun(!isProxied, isProxied, true, false, "1.1.0", "1.2.1", "1.1.0", "1.1.0");
			equal(ro.upgraded, false, '${label} --readonly leaves upgrade state false');
			equal(ro.wroteLocalVersion, false, '${label} --readonly skips .local_version write');
			equal(ro.probed, false, '${label} --readonly skips DB probe');
			equal(ro.openedWriteTx, false, '${label} --readonly skips DB write');
			equal(ro.finalVersion, "1.1.0", '${label} --readonly keeps bd_version');

			// Preview mode (--dry-run/--inspect) detects upgrade without consuming .local_version or touching DB.
			final preview = simulatePreRun(!isProxied, isProxied, false, true, "1.1.0", "1.2.1", "1.1.0", "1.1.0");
			equal(preview.upgraded, true, '${label} preview still detects upgrade');
			equal(preview.wroteLocalVersion, false, '${label} preview does not consume .local_version');
			equal(preview.probed, false, '${label} preview skips DB probe');
			equal(preview.openedWriteTx, false, '${label} preview skips DB write');
			equal(preview.finalVersion, "1.1.0", '${label} preview keeps bd_version');

			// Same version (.local_version == cliVersion) skips DB probe and write completely.
			final sameVer = simulatePreRun(!isProxied, isProxied, false, false, "1.2.1", "1.2.1", "1.1.0", "1.1.0");
			equal(sameVer.upgraded, false, '${label} same version not upgraded');
			equal(sameVer.probed, false, '${label} same version skips DB probe');
			equal(sameVer.openedWriteTx, false, '${label} same version skips DB write');
		}
	}

	static function detectLocalVersionUpgradeContracts():Void {
		// First run (no .local_version file).
		final first = detectLocalVersionUpgrade("1.2.1", "");
		equal(first.upgraded, false, "first run not upgraded");
		equal(first.previousVersion, "", "first run empty previous");
		equal(first.shouldWriteLocalVersion, true, "first run writes .local_version");

		// Same version (including trailing newline).
		final same = detectLocalVersionUpgrade("1.2.1", "1.2.1\n");
		equal(same.upgraded, false, "same version not upgraded");
		equal(same.previousVersion, "", "same version empty previous");
		equal(same.shouldWriteLocalVersion, false, "same version skips write");

		// Upgrade from older version (with surrounding whitespace).
		final up = detectLocalVersionUpgrade("1.2.1", "  1.1.0\n");
		equal(up.upgraded, true, "older version flags upgrade");
		equal(up.previousVersion, "1.1.0", "older version sets trimmed previous");
		equal(up.shouldWriteLocalVersion, true, "older version writes .local_version");

		// Downgrade from newer version (ignored for upgrade banner, still rewrites .local_version).
		final down = detectLocalVersionUpgrade("1.2.1", "99.99.99");
		equal(down.upgraded, false, "downgrade does not flag upgrade");
		equal(down.previousVersion, "", "downgrade keeps previousVersion empty");
		equal(down.shouldWriteLocalVersion, true, "downgrade updates .local_version");

		// Equal numeric prerelease -> not an upgrade, but text differs so rewrites .local_version.
		final pre = detectLocalVersionUpgrade("1.2.1", "1.2.1-rc1");
		equal(pre.upgraded, false, "equal numeric prerelease not upgrade");
		equal(pre.previousVersion, "", "equal numeric prerelease empty previous");
		equal(pre.shouldWriteLocalVersion, true, "different string writes .local_version");
	}

	static function getVersionsSinceContracts():Void {
		final recent = InfoChanges.recent;
		assertTrue(recent.length >= 4, "InfoChanges.recent has entries");
		final latest = recent[0].version;
		final oldest = recent[recent.length - 1].version;

		// 1. Found in middle -> chronological oldest-first slice.
		final since110 = getVersionsSince(recent, "1.1.0");
		equal(since110.length, 2, "two versions since 1.1.0");
		equal(since110[0].version, "1.1.2", "oldest newer version first (1.1.2)");
		equal(since110[1].version, "1.2.1", "newest version last (1.2.1)");

		// 2. Found oldest -> all except oldest, oldest-first.
		final sinceOldest = getVersionsSince(recent, oldest);
		equal(sinceOldest.length, recent.length - 1, "all entries after oldest");
		equal(sinceOldest[0].version, recent[recent.length - 2].version, "first is second-oldest");
		equal(sinceOldest[sinceOldest.length - 1].version, latest, "last is latest");

		// 3. Already newest (index 0) -> empty array.
		final sinceLatest = getVersionsSince(recent, latest);
		equal(sinceLatest.length, 0, "latest returns empty");

		// 4. Unknown version -> all entries (original order).
		final sinceUnknown = getVersionsSince(recent, "0.1.0");
		equal(sinceUnknown.length, recent.length, "unknown returns all entries");
		equal(sinceUnknown[0].version, latest, "unknown keeps newest-first order");

		// 5. Empty string -> all entries (original order).
		final sinceEmpty = getVersionsSince(recent, "");
		equal(sinceEmpty.length, recent.length, "empty returns all entries");
		equal(sinceEmpty[0].version, latest, "empty keeps newest-first order");

		// 6. Empty changelog list -> empty result.
		equal(getVersionsSince([], "1.0.0").length, 0, "empty changelog returns empty");
	}

	static function notificationAndSessionStateContracts():Void {
		// Embedded mode notification (no doctor line).
		final embeddedNotice = renderUpgradeNotification("1.1.0", "1.2.1", false);
		equal(embeddedNotice, "🔄 bd upgraded from v1.1.0 to v1.2.1 since last use\n" + "💡 Run 'bd upgrade review' to see what changed\n\n",
			"embedded upgrade notification");

		// Server mode notification (includes doctor line).
		final serverNotice = renderUpgradeNotification("1.1.0", "1.2.1", true);
		equal(serverNotice,
			"🔄 bd upgraded from v1.1.0 to v1.2.1 since last use\n" + "💡 Run 'bd upgrade review' to see what changed\n" +
			"💊 Run 'bd doctor' to verify upgrade completed cleanly\n\n",
			"server upgrade notification");

		// Session state lifecycle (matching TestMaybeShowUpgradeNotification).
		final state = new UpgradeSessionState();
		equal(state.consumeNotification("1.2.1", false), null, "no notice when not upgraded");
		equal(state.acknowledged, false, "not marked acknowledged when not upgraded");

		state.applySignal(detectLocalVersionUpgrade("1.2.1", "1.1.0"));
		equal(state.upgraded, true, "signal marks upgraded");
		equal(state.previousVersion, "1.1.0", "signal stores previous version");

		final firstNotice = state.consumeNotification("1.2.1", false);
		equal(firstNotice, embeddedNotice, "first consume emits notification");
		equal(state.acknowledged, true, "first consume marks acknowledged");
		equal(state.consumeNotification("1.2.1", false), null, "second consume is suppressed");

		// markAcknowledged (used by `bd upgrade ack`) clears upgraded while keeping previousVersion.
		final ackState = new UpgradeSessionState();
		ackState.applySignal(detectLocalVersionUpgrade("1.2.1", "1.1.0"));
		ackState.markAcknowledged();
		equal(ackState.acknowledged, true, "markAcknowledged sets acknowledged");
		equal(ackState.upgraded, false, "markAcknowledged clears upgraded");
		equal(ackState.previousVersion, "1.1.0", "markAcknowledged retains previousVersion");
		equal(ackState.consumeNotification("1.2.1", true), null, "acknowledged state emits no notice");

		ackState.reset();
		equal(ackState.upgraded, false, "reset clears upgraded");
		equal(ackState.previousVersion, "", "reset clears previousVersion");
		equal(ackState.acknowledged, false, "reset clears acknowledged");
	}

	static function metadataAckUpdateContracts():Void {
		final isAbs = (p:String) -> StringTools.startsWith(p, "/");

		// 1. Absent metadata.json creates DefaultConfig() with last_bd_version.
		switch updateMetadataJsonForAck(null, "1.2.1", isAbs) {
			case Failure(message):
				fail('absent metadata failed: ${message}');
			case Success(updated):
				equal(updated.previousVersion, "", "absent previousVersion empty");
				equal(updated.encoded, '{\n  "database": "beads.db",\n  "last_bd_version": "1.2.1"\n}', "default metadata.json");
		}

		// 2. Existing embedded metadata preserves all known keys + strips absolute dolt_data_dir.
		final existing = '{\n'
			+ '  "database": "dolt",\n'
			+ '  "backend": "dolt",\n'
			+ '  "deletions_retention_days": 7,\n'
			+ '  "dolt_mode": "embedded",\n'
			+ '  "dolt_database": "demo",\n'
			+ '  "dolt_data_dir": "/abs/skip/me",\n'
			+ '  "project_id": "11111111-2222-4333-8444-555555555555",\n'
			+ '  "stale_closed_issues_days": 30,\n'
			+ '  "last_bd_version": "1.1.0"\n'
			+ '}';
		switch updateMetadataJsonForAck(existing, "1.2.1", isAbs) {
			case Failure(message):
				fail('existing metadata failed: ${message}');
			case Success(updated):
				equal(updated.previousVersion, "1.1.0", "reads previous last_bd_version");
				equal(updated.encoded,
					'{\n'
					+ '  "database": "dolt",\n'
					+ '  "backend": "dolt",\n'
					+ '  "deletions_retention_days": 7,\n'
					+ '  "dolt_mode": "embedded",\n'
					+ '  "dolt_database": "demo",\n'
					+ '  "project_id": "11111111-2222-4333-8444-555555555555",\n'
					+ '  "stale_closed_issues_days": 30,\n'
					+ '  "last_bd_version": "1.2.1"\n'
					+ '}',
					"preserves known fields and strips absolute dolt_data_dir");
		}

		// 3. Preserves custom unknown top-level keys (string, number, nested object, array) & relative dolt_data_dir.
		final withCustom = '{\n'
			+ '  "database": "dolt",\n'
			+ '  "backend": "dolt",\n'
			+ '  "dolt_data_dir": "rel/dolt",\n'
			+ '  "custom_note": "keep <me> & friends",\n'
			+ '  "custom_meta": {"enabled": true, "tags": ["a", "b"]}\n'
			+ '}';
		switch updateMetadataJsonForAck(withCustom, "1.2.1", isAbs) {
			case Failure(message):
				fail('custom metadata failed: ${message}');
			case Success(updated):
				equal(updated.previousVersion, "", "missing last_bd_version reads as empty");
				assertTrue(updated.encoded.indexOf('"dolt_data_dir": "rel/dolt"') >= 0, "keeps relative dolt_data_dir");
				assertTrue(updated.encoded.indexOf('"last_bd_version": "1.2.1"') >= 0, "writes last_bd_version");
				assertTrue(updated.encoded.indexOf('"custom_note": "keep \\u003cme\\u003e \\u0026 friends"') >= 0,
					"preserves and HTML-escapes custom string key");
				assertTrue(updated.encoded.indexOf('"custom_meta": {\n    "enabled": true,\n    "tags": [\n      "a",\n      "b"\n    ]\n  }') >= 0,
					"preserves nested custom object key");
		}

		// 4. Rejects malformed JSON or wrong-typed known fields.
		switch updateMetadataJsonForAck("{broken", "1.2.1", isAbs) {
			case Failure(_):
				assertTrue(true, "malformed JSON rejected");
			case Success(_):
				fail("expected malformed JSON to fail");
		}
		switch updateMetadataJsonForAck('{"database":"dolt","dolt_server_port":"bad"}', "1.2.1", isAbs) {
			case Failure(message):
				assertTrue(message.indexOf("dolt_server_port") >= 0, "type mismatch names field");
			case Success(_):
				fail("expected wrong-typed int field to fail");
		}
	}

	static function upgradeHelpContracts():Void {
		final globals = "Global Flags:\n      --json   Output in JSON format\n";

		final group = upgradeGroupHelp(globals);
		assertTrue(StringTools.startsWith(group, "Commands for checking bd version upgrades and reviewing changes.\n"), "upgrade group help intro");
		assertTrue(group.indexOf("Available Commands:\n  ack         Acknowledge the current bd version\n  review      Review changes since last bd version\n  status      Check if bd version has changed\n") >= 0,
			"upgrade group help subcommand padding");
		assertTrue(StringTools.endsWith(group, '\nUse "bd upgrade [command] --help" for more information about a command.\n'), "upgrade group help footer");

		final status = upgradeStatusHelp(globals);
		assertTrue(StringTools.startsWith(status, "Check if bd has been upgraded since you last used it.\n"), "upgrade status help intro");
		assertTrue(status.indexOf("Usage:\n  bd upgrade status [flags]\n\nFlags:\n  -h, --help   help for status\n\nGlobal Flags:") >= 0,
			"upgrade status help usage/flags");
		assertTrue(status.indexOf("Use \"bd upgrade") < 0, "upgrade status leaf has no group footer");

		final review = upgradeReviewHelp(globals);
		assertTrue(StringTools.startsWith(review, "Show what's new in bd since the last version you used.\n"), "upgrade review help intro");
		assertTrue(review.indexOf("Usage:\n  bd upgrade review [flags]\n\nFlags:\n  -h, --help   help for review\n\nGlobal Flags:") >= 0,
			"upgrade review help usage/flags");

		final ack = upgradeAckHelp(globals);
		assertTrue(StringTools.startsWith(ack, "Mark the current bd version as acknowledged.\n"), "upgrade ack help intro");
		assertTrue(ack.indexOf("Usage:\n  bd upgrade ack [flags]\n\nFlags:\n  -h, --help   help for ack\n\nGlobal Flags:") >= 0,
			"upgrade ack help usage/flags");
	}

	static function upgradeStatusViewContracts():Void {
		// Human outputs across all 5 branches.
		equal(renderUpgradeStatusHuman(true, "1.1.2", "1.2.1", 1),
			"✨ bd upgraded from v1.1.2 to v1.2.1\n   1 version with changes available\n\nRun 'bd upgrade review' to see what changed\n",
			"status human singular");
		equal(renderUpgradeStatusHuman(true, "1.1.0", "1.2.1", 2),
			"✨ bd upgraded from v1.1.0 to v1.2.1\n   2 versions with changes available\n\nRun 'bd upgrade review' to see what changed\n",
			"status human plural");
		equal(renderUpgradeStatusHuman(true, "1.2.0", "1.2.1", 0), "✨ bd upgraded from v1.2.0 to v1.2.1\n",
			"status human upgraded with zero documented changes");
		equal(renderUpgradeStatusHuman(false, "", "1.2.1", 0), "bd version: v1.2.1 (first run or version tracking just enabled)\n", "status human first run");
		equal(renderUpgradeStatusHuman(false, "1.1.0", "1.2.1", 0), "bd version: v1.2.1 (no upgrade detected)\n", "status human no upgrade detected");

		// JSON outputs (upgraded true with/without changes, upgraded false).
		equal(renderUpgradeStatusJson(false, "", "1.2.1", false), '{\n  "current_version": "1.2.1",\n  "schema_version": 1,\n  "upgraded": false\n}\n',
			"status json not upgraded omits previous_version & changes_available");
		equal(renderUpgradeStatusJson(true, "1.1.0", "1.2.1", true),
			'{\n  "changes_available": true,\n  "current_version": "1.2.1",\n  "previous_version": "1.1.0",\n  "schema_version": 1,\n  "upgraded": true\n}\n',
			"status json upgraded with changes");
		equal(renderUpgradeStatusJson(true, "1.2.0", "1.2.1", false),
			'{\n  "changes_available": false,\n  "current_version": "1.2.1",\n  "previous_version": "1.2.0",\n  "schema_version": 1,\n  "upgraded": true\n}\n',
			"status json upgraded without changes");
	}

	static function upgradeReviewViewContracts():Void {
		// No previous version (also returned in --json mode per upstream quirk).
		equal(renderUpgradeReviewHuman(false, "", "1.2.1", []), "No previous version recorded\nRun 'bd info --whats-new' to see recent changes\n",
			"review human no previous version");

		// Not upgraded with previous version (also returned in --json mode per upstream quirk).
		equal(renderUpgradeReviewHuman(false, "1.1.0", "1.2.1", []),
			"You're already on v1.2.1 (no upgrade detected)\nRun 'bd info --whats-new' to see recent changes\n", "review human not upgraded");

		// Upgraded with empty changelog slice.
		equal(renderUpgradeReviewHuman(true, "1.2.0", "1.2.1", []),
			"\n🔄 Upgraded from v1.2.0 to v1.2.1\n"
			+ "============================================================\n\n"
			+ "v1.2.1 is newer than v1.2.0 but not in changelog\n"
			+ "Run 'bd info --whats-new' to see recent documented changes\n",
			"review human empty changelog");

		// Upgraded with multiple chronological entries.
		final sampleEntries:Array<VersionChange> = [
			{version: "1.1.2", date: "2026-07-26", changes: ["FIX: drift & recovery"]},
			{version: "1.2.1", date: "2026-08-11", changes: ["MIGRATION: events -> dolt_ignored", "NEW: `bd sync`"]}
		];
		equal(renderUpgradeReviewHuman(true, "1.1.0", "1.2.1", sampleEntries),
			"\n🔄 Upgraded from v1.1.0 to v1.2.1\n"
			+ "============================================================\n\n"
			+ "## v1.1.2 (2026-07-26)\n\n"
			+ "  • FIX: drift & recovery\n\n"
			+ "## v1.2.1 (2026-08-11) ← current\n\n"
			+ "  • MIGRATION: events -> dolt_ignored\n"
			+ "  • NEW: `bd sync`\n\n"
			+ "💡 Run 'bd upgrade ack' to mark this version as seen\n\n",
			"review human chronological entries");

		// JSON output without envelope (alphabetical keys inside new_versions objects + HTML escaping).
		equal(renderUpgradeReviewJson("1.2.1", "1.1.0", sampleEntries, false),
			'{\n'
			+ '  "current_version": "1.2.1",\n'
			+ '  "new_versions": [\n'
			+ '    {\n'
			+ '      "changes": [\n'
			+ '        "FIX: drift \\u0026 recovery"\n'
			+ '      ],\n'
			+ '      "date": "2026-07-26",\n'
			+ '      "version": "1.1.2"\n'
			+ '    },\n'
			+ '    {\n'
			+ '      "changes": [\n'
			+ '        "MIGRATION: events -\\u003e dolt_ignored",\n'
			+ '        "NEW: `bd sync`"\n'
			+ '      ],\n'
			+ '      "date": "2026-08-11",\n'
			+ '      "version": "1.2.1"\n'
			+ '    }\n'
			+ '  ],\n'
			+ '  "previous_version": "1.1.0",\n'
			+ '  "schema_version": 1\n'
			+ '}\n',
			"review json map-sorted order with HTML escaping");

		// JSON output with BD_JSON_ENVELOPE=1 (struct order: version, date, changes).
		equal(renderUpgradeReviewJson("1.2.1", "1.1.0", [sampleEntries[0]], true),
			'{\n'
			+ '  "current_version": "1.2.1",\n'
			+ '  "new_versions": [\n'
			+ '    {\n'
			+ '      "version": "1.1.2",\n'
			+ '      "date": "2026-07-26",\n'
			+ '      "changes": [\n'
			+ '        "FIX: drift \\u0026 recovery"\n'
			+ '      ]\n'
			+ '    }\n'
			+ '  ],\n'
			+ '  "previous_version": "1.1.0",\n'
			+ '  "schema_version": 1\n'
			+ '}\n',
			"review json struct order for envelope");

		// JSON output with empty new_versions array.
		equal(renderUpgradeReviewJson("1.2.1", "1.2.0", [], false),
			'{\n'
			+ '  "current_version": "1.2.1",\n'
			+ '  "new_versions": [],\n'
			+ '  "previous_version": "1.2.0",\n'
			+ '  "schema_version": 1\n'
			+ '}\n',
			"review json empty new_versions");
	}

	static function upgradeAckViewContracts():Void {
		equal(renderUpgradeAckHuman("1.2.1", "1.2.1"), "✓ Already on v1.2.1\n", "ack human already current");
		equal(renderUpgradeAckHuman("1.2.1", ""), "✓ Acknowledged bd v1.2.1\n", "ack human first time");
		equal(renderUpgradeAckHuman("1.2.1", "1.1.0"), "✓ Acknowledged upgrade from v1.1.0 to v1.2.1\n", "ack human from previous");

		equal(renderUpgradeAckJson("1.2.1", ""),
			'{\n  "acknowledged": true,\n  "current_version": "1.2.1",\n  "previous_version": "",\n  "schema_version": 1\n}\n', "ack json empty previous");
		equal(renderUpgradeAckJson("1.2.1", "1.1.0"),
			'{\n  "acknowledged": true,\n  "current_version": "1.2.1",\n  "previous_version": "1.1.0",\n  "schema_version": 1\n}\n', "ack json with previous");
		equal(renderUpgradeAckJson("1.2.1", "1.2.1"),
			'{\n  "acknowledged": true,\n  "current_version": "1.2.1",\n  "previous_version": "1.2.1",\n  "schema_version": 1\n}\n',
			"ack json idempotent re-ack");

		equal(renderUpgradeErrorWithHintJson("No active beads workspace found.", "run 'bd where'", false),
			'{\n  "error": "No active beads workspace found.",\n  "hint": "run \'bd where\'",\n  "schema_version": 1\n}\n', "error with hint json legacy");
		equal(renderUpgradeErrorWithHintJson("No active beads workspace found.", "run 'bd where'", true),
			'{\n  "data": {\n    "error": "No active beads workspace found.",\n    "hint": "run \'bd where\'"\n  },\n  "schema_version": 1\n}\n',
			"error with hint json envelope");
	}

	static function assertTrue(cond:Bool, label:String):Void {
		assertions++;
		if (!cond)
			fail('assertion failed: ${label}');
	}

	static function equal<T>(actual:T, expected:T, label:String):Void {
		assertions++;
		if (actual != expected)
			fail('mismatch (${label}):\n  expected: ${expected}\n  actual:   ${actual}');
	}

	static function fail(message:String):Void {
		Sys.stderr().writeString('FAIL: ${message}\n');
		Sys.exit(1);
	}
}
