package beadshx.store;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.ProxiedServerRules.PROXIED_KIND_PROXY;
import beadshx.store.ProxiedServerRules.PROXIED_PID_FILE;
import beadshx.store.ProxiedServerRules.PROXIED_SECRET_FILE;
import beadshx.store.ProxiedServerRules.PROXIED_SIDECAR_FILE;
import beadshx.store.ProxiedServerRules.ProxyPidFile;
import beadshx.store.ProxiedServerRules.decodeProxiedClientInfo;
import beadshx.store.ProxiedServerRules.decodeProxyPidFile;
import beadshx.store.ProxiedServerRules.resolveSidecarPath;
import beadshx.store.ProxiedServerRules.sha256HexString;
import beadshx.store.ProxiedServerRules.validateProxyPidFileV2;
import beadshx.store.ProxiedServerRules.validateProxySecret;
#if (go || go_output)
import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;
import beadshx.config.LayeredConfig.environmentValue;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.exec.ExecPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.io.IoPkg;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.Procid.ProcidAccess;
import beadshx.workspace.GateLocks.GateLock;
import beadshx.workspace.GateLocks.GateLockAccess;
import haxe.Int64;
#end

/** Per-record force-stop recovery report (`proxy.ForceStopReport` / `doltStopRecordResult`). */
typedef ProxiedForceStopRecord = {
	final recordFound:Bool;
	final recordPath:String;
	final lockWasHeld:Bool;
	final pid:Int;
	final executable:String;
	final processWasGone:Bool;
	final signalSent:Bool;
	final quarantinedPath:String;
}

/** Combined proxy + backend force-stop recovery report (`proxy.ForceStopReport`). */
typedef ProxiedForceStopReport = {
	final recordFound:Bool;
	final recordPath:String;
	final lockWasHeld:Bool;
	final pid:Int;
	final executable:String;
	final processWasGone:Bool;
	final signalSent:Bool;
	final quarantinedPath:String;
	final backend:Null<ProxiedForceStopRecord>;
}

/** Result of verified proxied shutdown (`proxy.Shutdown`). */
enum ProxiedShutdownOutcome {
	/** Both proxy and backend verified stopped cleanly. */
	ProxiedStopped;

	/** One or more live records could not be cryptographically/schema verified (`--force` eligible). */
	ProxiedUnverifiable(message:String);

	/** Non-recoverable shutdown error (permission, I/O, or lock timeout). */
	ProxiedFailed(message:String);
}

/** Result of `ProxiedControlClient.forceStopUnverified`. */
typedef ProxiedForceStopResult = {
	final report:ProxiedForceStopReport;
	final error:Null<String>;
}

/**
	Pure rules and Go-native control client for proxied Dolt servers
	(`internal/storage/dbproxy/proxy/{shutdown,force_stop,control}.go`).

	Why: `bd dolt stop [--force]` in proxied-server mode must stop the verified
	proxy and backend processes through their control socket and lock/pid
	records without ever killing an unrelated process, and `--force` recovery
	must verify both executable identity (`bd` or `dolt`) and workspace scope
	before signaling an unverifiable/legacy PID record.
**/
@:goNative
final class ProxiedControlClient {
	/** Lock file held by the `db-proxy` process (`proxy.LockFileName`). */
	public static inline final LOCK_FILE_NAME = "proxy.lock";

	/** Log file written by the `db-proxy` process (`proxy.LogFileName`). */
	public static inline final LOG_FILE_NAME = "proxy.log";

	/** Spawn marker file written while starting a proxy (`proxy.spawnMarkerFileName`). */
	public static inline final SPAWN_MARKER_FILE_NAME = "proxy.spawn";

	/** Monotonic stop-epoch file advanced before shutdown (`proxy.stopEpochFileName`). */
	public static inline final STOP_EPOCH_FILE_NAME = "proxy.stop-epoch";

	/** Backend child PID file name (`server.PIDFileName`). */
	public static inline final BACKEND_PID_FILE_NAME = "proxy-child.pid";

	/** Backend child lock file name (`server.LockFileName`). */
	public static inline final BACKEND_LOCK_FILE_NAME = "proxy-child.lock";

	/** Backend record kind string (`pidfile.KindDoltBackend`). */
	public static inline final KIND_BACKEND = "dolt-backend";

	/** Reports whether `outcome` is an unverifiable-record refusal eligible for `--force` recovery. */
	public static function canForceStopUnverified(outcome:ProxiedShutdownOutcome):Bool {
		return switch outcome {
			case ProxiedUnverifiable(_): true;
			case ProxiedStopped | ProxiedFailed(_): false;
		};
	}

	/**
		Normalizes an executable path or comm name to its lowercase basename
		with any trailing `.exe` removed (`normalizeForceStopExecutable`).

		@param raw Raw process executable path or name.
		@return Normalized basename such as `"bd"` or `"dolt"`.
	**/
	public static function normalizeForceStopExecutable(raw:String):String {
		var trimmed = goTrimSpace(raw);
		final slash = trimmed.lastIndexOf("/");
		if (slash >= 0)
			trimmed = trimmed.substr(slash + 1);
		final backslash = trimmed.lastIndexOf("\\");
		if (backslash >= 0)
			trimmed = trimmed.substr(backslash + 1);
		final lower = trimmed.toLowerCase();
		if (StringTools.endsWith(lower, ".exe"))
			return lower.substr(0, lower.length - 4);
		return lower;
	}

	/**
		Reports whether `normalizedExe` is one of the two executables (`bd` or
		`dolt`) permitted for `--force` unverified recovery.

		@param normalizedExe Output of `normalizeForceStopExecutable`.
		@return `true` only for `"bd"` or `"dolt"`.
	**/
	public static function isAllowedForceStopExecutable(normalizedExe:String):Bool {
		return normalizedExe == "bd" || normalizedExe == "dolt";
	}

	/**
		Formats one authenticated control-socket `IDENT` request line.

		@param secret 64-character hex control secret.
		@param nonceHex 32-character hex request nonce.
		@return Newline-terminated protocol line.
	**/
	public static function formatControlIdentLine(secret:String, nonceHex:String):String {
		return 'IDENT ${secret} ${nonceHex}\n';
	}

	/**
		Formats one authenticated control-socket `SHUTDOWN` request line.

		@param secret 64-character hex control secret.
		@param nonceHex 32-character hex request nonce.
		@return Newline-terminated protocol line.
	**/
	public static function formatControlShutdownLine(secret:String, nonceHex:String):String {
		return 'SHUTDOWN ${secret} ${nonceHex}\n';
	}

	/**
		Formats the quarantined filename for a stale or unverified PID record
		(`<pidFileName>.stale-<unixSeconds>`).

		@param pidFileName Base PID file name (e.g. `"proxy.pid"`).
		@param unixSeconds Unix timestamp seconds.
		@return Quarantined filename.
	**/
	public static function quarantineRecordName(pidFileName:String, unixSeconds:Int):String {
		return '${pidFileName}.stale-${unixSeconds}';
	}

	/**
		Returns the canonical proxied control file paths under `rootDir`
		matching `proxy.ControlFilePaths` (`internal/storage/dbproxy/proxy/shutdown.go:122-140`).

		@param rootDir Proxied server root directory.
		@param join Path joiner matching `filepath.Join`.
		@return Fixed ordered list of control file paths.
	**/
	public static function controlFilePaths(rootDir:String, join:(String, String) -> String):Array<String> {
		return [
			join(rootDir, PROXIED_PID_FILE),
			join(rootDir, LOCK_FILE_NAME),
			join(rootDir, LOG_FILE_NAME),
			join(rootDir, PROXIED_SECRET_FILE),
			join(rootDir, SPAWN_MARKER_FILE_NAME),
			join(rootDir, STOP_EPOCH_FILE_NAME),
			join(rootDir, BACKEND_PID_FILE_NAME),
			join(rootDir, BACKEND_LOCK_FILE_NAME)
		];
	}

	/**
		Reports whether `cmdLine` contains any workspace path in `candidateRoots`
		at token/path boundaries (so sibling directories like `<root>2` or
		`/prefix<root>` never match).
	**/
	public static function commandLineMatchesWorkspaceRoot(cmdLine:String, candidateRoots:Array<String>):Bool {
		if (cmdLine == null || cmdLine == "" || candidateRoots == null)
			return false;
		for (candidate in candidateRoots) {
			if (candidate == null)
				continue;
			var needle = goTrimSpace(candidate);
			while (needle.length > 1 && (StringTools.endsWith(needle, "/") || StringTools.endsWith(needle, "\\")))
				needle = needle.substr(0, needle.length - 1);
			if (needle == "")
				continue;
			var searchFrom = 0;
			while (searchFrom <= cmdLine.length - needle.length) {
				final idx = cmdLine.indexOf(needle, searchFrom);
				if (idx < 0)
					break;
				final leftOk = idx == 0 || isCmdLeftBoundary(cmdLine.charAt(idx - 1));
				final endIdx = idx + needle.length;
				final rightOk = endIdx == cmdLine.length || isCmdRightBoundary(cmdLine.charAt(endIdx));
				if (leftOk && rightOk)
					return true;
				searchFrom = idx + 1;
			}
		}
		return false;
	}

	static function isCmdLeftBoundary(ch:String):Bool {
		return ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == "=" || ch == "\"" || ch == "'";
	}

	static function isCmdRightBoundary(ch:String):Bool {
		return ch == " " || ch == "\t" || ch == "\r" || ch == "\n" || ch == "/" || ch == "\\" || ch == "\"" || ch == "'";
	}

	#if (go || go_output)
	static inline final MAX_CONTROL_FILE_BYTES = 65536;

	/**
		Resolves the proxied server root directory for `beadsDir`, honoring
		`BEADS_PROXIED_SERVER_ROOT_PATH`, sidecar `root_path`, and the workspace
		Dolt data directory (`doltserver.ResolveProxiedServerRootPath`).

		@param beadsDir Resolved `.beads` workspace directory.
		@return Resolved absolute server root directory or an error string.
	**/
	public static function resolveRootPath(beadsDir:String):StoreResult<String> {
		final envRoot = environmentValue("BEADS_PROXIED_SERVER_ROOT_PATH");
		if (envRoot != "")
			return Success(resolveSidecarPath(beadsDir, envRoot, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));

		final sidecarPath = FilepathPkg.join(beadsDir, PROXIED_SIDECAR_FILE);
		switch readRegularFileBounded(sidecarPath, MAX_CONTROL_FILE_BYTES) {
			case BoundedFileBytes(data):
				switch decodeProxiedClientInfo(BytesPkg.newBuffer(data).stringValue()) {
					case Success(info) if (info.rootPath != ""):
						return Success(resolveSidecarPath(beadsDir, info.rootPath, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));
					case _:
				}
			case BoundedFileMissing | BoundedFileError(_):
		}

		final cfg = LayeredConfig.forWorkspace(beadsDir);
		if (cfg.sharedServerMode()) {
			final overrideDir = environmentValue("BEADS_SHARED_SERVER_DIR");
			if (overrideDir != "")
				return Success(FilepathPkg.join(overrideDir, "dolt"));
			final home = OsPkg.userHomeDir();
			if (home.value2 == null && home.value1 != "")
				return Success(FilepathPkg.join(home.value1, ".beads", "shared-server", "dolt"));
		}
		final envData = environmentValue("BEADS_DOLT_DATA_DIR");
		if (envData != "")
			return Success(resolveSidecarPath(beadsDir, envData, FilepathPkg.isAbs, (a, b) -> FilepathPkg.join(a, b)));
		switch readMetadataFields(beadsDir) {
			case MetadataFields(fields):
				return Success(ConfigProbes.doltDirectory(beadsDir, fields));
			case _:
		}
		return Success(FilepathPkg.join(beadsDir, "dolt"));
	}

	/**
		Sends a `SHUTDOWN` control-socket command to a running proxy listening
		on `127.0.0.1:<controlPort>` authenticated with `secret`.

		@param host Loopback address (e.g. `"127.0.0.1"`).
		@param controlPort Control listener port from `proxy.pid`.
		@param secret 64-character hex secret from `proxy.secret`.
		@return `null` when delivered cleanly, or an error string.
	**/
	public static function sendControlShutdown(host:String, controlPort:Int, secret:String):Null<String> {
		if (controlPort <= 0 || controlPort > 65535 || secret == "")
			return "control port or secret unavailable";
		final timeout = TimePkg.parseDuration("1s").value1;
		final dialed = NetPkg.dialTimeout("tcp", NetPkg.joinHostPort(host, Std.string(controlPort)), timeout);
		if (dialed.value2 != null || dialed.value1 == null)
			return 'dial control listener: ${dialed.value2 != null ? dialed.value2.text() : "nil connection"}';
		final conn = dialed.value1;
		conn.setDeadline(TimePkg.now().add(timeout));
		final nonce = sha256HexString('${UuidPkg.newString()}:${UuidPkg.newString()}').substr(0, 32);
		final wrote = IoPkg.writeString(conn, formatControlShutdownLine(secret, nonce));
		conn.close();
		var writeErr:Null<String> = null;
		if (wrote.value2 != null)
			writeErr = 'write control shutdown: ${wrote.value2.text()}';
		return writeErr;
	}

	/**
		Performs a verified shutdown of the proxied server and its backend
		under `rootDir` (`proxy.Shutdown`, `shutdown.go:84-120`).

		Advances the stop epoch, verifies v2 PID files, workspace `root_id`,
		and process birth tokens (`ProcidAccess.verify`), sends control-socket
		`SHUTDOWN` when available, terminates verified processes, confirms exit,
		and cleans up PID records. Refuses unverified/legacy records with
		`ProxiedUnverifiable` so `--force` recovery can take over.

		@param rootDir Proxied server root directory.
		@return Structured shutdown verdict.
	**/
	public static function shutdown(rootDir:String):ProxiedShutdownOutcome {
		final epochErr = advanceStopEpoch(rootDir);
		if (epochErr != null)
			return ProxiedFailed('proxy.Shutdown: publish stop epoch: $epochErr');

		final proxyOutcome = stopVerifiedRecord(rootDir, LOCK_FILE_NAME, PROXIED_PID_FILE, PROXIED_KIND_PROXY, true);
		final backendOutcome = stopVerifiedRecord(rootDir, BACKEND_LOCK_FILE_NAME, BACKEND_PID_FILE_NAME, KIND_BACKEND, false);

		return switch [proxyOutcome, backendOutcome] {
			case [ProxiedStopped, ProxiedStopped]:
				ProxiedStopped;
			case [ProxiedStopped, ProxiedUnverifiable(be)]:
				ProxiedUnverifiable('proxy.Shutdown partial: proxy stopped; backend left running: $be');
			case [ProxiedUnverifiable(pe), ProxiedStopped]:
				ProxiedUnverifiable('proxy.Shutdown partial: backend stopped; proxy left running: $pe');
			case [ProxiedUnverifiable(pe), ProxiedUnverifiable(be)]:
				ProxiedUnverifiable('proxy.Shutdown failed: proxy left running: $pe; backend left running: $be');
			case [ProxiedStopped, ProxiedFailed(be)]:
				ProxiedFailed('proxy.Shutdown partial: proxy stopped; backend left running: $be');
			case [ProxiedFailed(pe), ProxiedStopped]:
				ProxiedFailed('proxy.Shutdown partial: backend stopped; proxy left running: $pe');
			case [pe, be]:
				final pMsg = outcomeMessage(pe);
				final bMsg = outcomeMessage(be);
				ProxiedFailed('proxy.Shutdown failed: proxy left running: $pMsg; backend left running: $bMsg');
		};
	}

	/**
		Performs narrow `--force` recovery for unverifiable/legacy proxy and
		backend records (`proxy.ForceStopUnverified`, `force_stop.go:55-86`).

		Refuses to signal any live PID unless its executable basename is `bd`
		or `dolt` AND its command line ties it to `rootDir`.

		@param rootDir Proxied server root directory.
		@return Detailed recovery report plus optional terminal error.
	**/
	public static function forceStopUnverified(rootDir:String):ProxiedForceStopResult {
		final epochErr = advanceStopEpoch(rootDir);
		final emptyProxy:ProxiedForceStopReport = {
			recordFound: false,
			recordPath: FilepathPkg.join(rootDir, PROXIED_PID_FILE),
			lockWasHeld: false,
			pid: 0,
			executable: "",
			processWasGone: false,
			signalSent: false,
			quarantinedPath: "",
			backend: null
		};
		if (epochErr != null)
			return {report: emptyProxy, error: 'proxy.ForceStopUnverified: publish stop epoch: $epochErr'};

		final proxyRes = forceStopOneRecord(rootDir, LOCK_FILE_NAME, PROXIED_PID_FILE, PROXIED_KIND_PROXY);
		final backendRes = forceStopOneRecord(rootDir, BACKEND_LOCK_FILE_NAME, BACKEND_PID_FILE_NAME, KIND_BACKEND);

		var backendReport:Null<ProxiedForceStopRecord> = null;
		if (backendRes.record.recordFound || backendRes.error != null)
			backendReport = backendRes.record;
		final combinedErrors = new Array<String>();
		if (proxyRes.error != null)
			combinedErrors.push(proxyRes.error);
		if (backendRes.error != null)
			combinedErrors.push(backendRes.error);
		var combinedErr:Null<String> = null;
		if (combinedErrors.length > 0)
			combinedErr = combinedErrors.join("\n");

		return {
			report: {
				recordFound: proxyRes.record.recordFound,
				recordPath: proxyRes.record.recordPath,
				lockWasHeld: proxyRes.record.lockWasHeld,
				pid: proxyRes.record.pid,
				executable: proxyRes.record.executable,
				processWasGone: proxyRes.record.processWasGone,
				signalSent: proxyRes.record.signalSent,
				quarantinedPath: proxyRes.record.quarantinedPath,
				backend: backendReport
			},
			error: combinedErr
		};
	}

	static function stopVerifiedRecord(rootDir:String, lockName:String, pidName:String, wantKind:String, tryControlSocket:Bool):ProxiedShutdownOutcome {
		final recordPath = FilepathPkg.join(rootDir, pidName);
		final recordData = switch readRegularFileBounded(recordPath, MAX_CONTROL_FILE_BYTES) {
			case BoundedFileMissing:
				return ProxiedStopped;
			case BoundedFileError(msg):
				return ProxiedFailed('read ${recordPath}: ${msg}');
			case BoundedFileBytes(bytes):
				bytes;
		};
		final pf = switch decodeProxyPidFile(BytesPkg.newBuffer(recordData).stringValue()) {
			case Failure(message):
				return ProxiedUnverifiable('malformed process record ${recordPath}: $message');
			case Success(v): v;
		};
		switch validateProxyPidFileV2(pf) {
			case PidFileLegacy(message):
				return ProxiedUnverifiable('legacy process record ${recordPath} (pid ${pf.pid}): $message');
			case PidFileMalformed(message):
				return ProxiedUnverifiable('malformed process record ${recordPath} (pid ${pf.pid}): $message');
			case PidFileValid:
		}
		if (pf.kind != wantKind)
			return ProxiedUnverifiable('process record ${recordPath} has kind "${pf.kind}", expected "${wantKind}"');
		if (pf.pid <= 1 || pf.pid == OsPkg.getpid())
			return ProxiedUnverifiable('process record ${recordPath} has unsafe or self pid ${pf.pid}');
		if (pf.controlPort < 0 || pf.controlPort > 65535)
			return ProxiedUnverifiable('process record ${recordPath} has invalid control port ${pf.controlPort}');

		final expectedRootId = resolveRootId(rootDir);
		if (expectedRootId == null)
			return ProxiedUnverifiable('cannot resolve root identity for ${rootDir} while verifying ${recordPath}');
		if (pf.rootId != expectedRootId)
			return ProxiedUnverifiable('root identity mismatch in ${recordPath}');

		switch ProcidAccess.verify(pf.pid, pf.birth) {
			case ProcidUnverifiable(message):
				return ProxiedUnverifiable('unverifiable pid ${pf.pid} in ${recordPath}: $message');
			case ProcidNotMatched:
				quarantineFile(rootDir, pidName);
				return ProxiedStopped;
			case ProcidMatched:
		}

		var controlShutdownSent = false;
		if (tryControlSocket && pf.controlPort > 0 && pf.controlPort <= 65535) {
			switch readRegularFileBounded(FilepathPkg.join(rootDir, PROXIED_SECRET_FILE), MAX_CONTROL_FILE_BYTES) {
				case BoundedFileBytes(secretBytes):
					switch validateProxySecret(BytesPkg.newBuffer(secretBytes).stringValue()) {
						case Success(secret):
							if (sendControlShutdown("127.0.0.1", pf.controlPort, secret) == null) controlShutdownSent = true;
						case Failure(_):
					}
				case BoundedFileMissing | BoundedFileError(_):
			}
		}

		final found = OsPkg.findProcess(pf.pid);
		if (found.value2 == null && found.value1 != null) {
			var exited = false;
			if (controlShutdownSent) {
				for (_ in 0...20) {
					Sys.sleep(0.05);
					if (found.value1.signal(SyscallPkg.signal(0)) != null) {
						exited = true;
						break;
					}
				}
			}
			if (!exited) {
				found.value1.signal(SyscallPkg.signal(15));
				for (_ in 0...20) {
					Sys.sleep(0.1);
					if (found.value1.signal(SyscallPkg.signal(0)) != null) {
						exited = true;
						break;
					}
				}
			}
			if (!exited) {
				found.value1.signal(SyscallPkg.signal(9));
				Sys.sleep(0.1);
			}
		}
		OsPkg.remove(recordPath);
		return ProxiedStopped;
	}

	static function forceStopOneRecord(rootDir:String, lockName:String, pidName:String,
			wantKind:String):{final record:ProxiedForceStopRecord; final error:Null<String>;} {
		final recordPath = FilepathPkg.join(rootDir, pidName);
		final lockPath = FilepathPkg.join(rootDir, lockName);
		var lockWasHeld = false;
		var heldLock:Null<GateLock> = null;
		switch GateLockAccess.tryExclusive(lockPath) {
			case GateLockHeld(l):
				heldLock = l;
			case GateLockBusy:
				lockWasHeld = true;
			case GateLockUnsupported | GateLockFileMissing:
			case GateLockOpenFailed(err) | GateLockFailed(err):
				return {
					record: {
						recordFound: false,
						recordPath: recordPath,
						lockWasHeld: false,
						pid: 0,
						executable: "",
						processWasGone: false,
						signalSent: false,
						quarantinedPath: ""
					},
					error: 'proxy.ForceStopUnverified: probe ${lockPath}: $err'
				};
		}

		final finish = function(rec:ProxiedForceStopRecord, err:Null<String>):{final record:ProxiedForceStopRecord; final error:Null<String>;} {
			if (heldLock != null)
				heldLock.release();
			return {record: rec, error: err};
		};

		final recordData = switch readRegularFileBounded(recordPath, MAX_CONTROL_FILE_BYTES) {
			case BoundedFileMissing:
				return finish({
					recordFound: false,
					recordPath: recordPath,
					lockWasHeld: lockWasHeld,
					pid: 0,
					executable: "",
					processWasGone: false,
					signalSent: false,
					quarantinedPath: ""
				}, null);
			case BoundedFileError(msg):
				return finish({
					recordFound: false,
					recordPath: recordPath,
					lockWasHeld: lockWasHeld,
					pid: 0,
					executable: "",
					processWasGone: false,
					signalSent: false,
					quarantinedPath: ""
				}, 'proxy.ForceStopUnverified: read ${recordPath}: ${msg}');
			case BoundedFileBytes(bytes):
				bytes;
		};

		final pf:ProxyPidFile = switch decodeProxyPidFile(BytesPkg.newBuffer(recordData).stringValue()) {
			case Failure(message):
				return finish({
					recordFound: true,
					recordPath: recordPath,
					lockWasHeld: lockWasHeld,
					pid: 0,
					executable: "",
					processWasGone: false,
					signalSent: false,
					quarantinedPath: ""
				}, 'proxy.ForceStopUnverified: malformed ${recordPath}: $message');
			case Success(v): v;
		};

		if (pf.pid <= 1 || pf.pid == OsPkg.getpid()) {
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: "",
				processWasGone: false,
				signalSent: false,
				quarantinedPath: ""
			}, 'proxy.ForceStopUnverified: record ${recordPath} has invalid pid ${pf.pid}');
		}
		if (pf.controlPort < 0 || pf.controlPort > 65535) {
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: "",
				processWasGone: false,
				signalSent: false,
				quarantinedPath: ""
			},
				'proxy.ForceStopUnverified: record ${recordPath} has invalid control port ${pf.controlPort}');
		}

		final found = OsPkg.findProcess(pf.pid);
		final alive = found.value2 == null && found.value1 != null && found.value1.signal(SyscallPkg.signal(0)) == null;
		if (!alive) {
			final qPath = quarantineFile(rootDir, pidName);
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: "",
				processWasGone: true,
				signalSent: false,
				quarantinedPath: qPath
			}, null);
		}

		final commRes = ExecPkg.command("ps", "-p", Std.string(pf.pid), "-o", "comm=").output();
		if (commRes.value2 != null) {
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: "",
				processWasGone: false,
				signalSent: false,
				quarantinedPath: ""
			},
				'proxy.ForceStopUnverified: inspect executable for pid ${pf.pid}: ${commRes.value2.message}');
		}
		final exe = normalizeForceStopExecutable(BytesPkg.newBuffer(commRes.value1).stringValue());
		if (!isAllowedForceStopExecutable(exe)) {
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: exe,
				processWasGone: false,
				signalSent: false,
				quarantinedPath: ""
			},
				'proxy.ForceStopUnverified: refusing to signal pid ${pf.pid} from ${recordPath}: executable basename is "${exe}", want bd or dolt');
		}

		final cmdRes = ExecPkg.command("ps", "-p", Std.string(pf.pid), "-o", "command=").output();
		if (cmdRes.value2 != null) {
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: exe,
				processWasGone: false,
				signalSent: false,
				quarantinedPath: ""
			},
				'proxy.ForceStopUnverified: refusing to signal pid ${pf.pid} from ${recordPath}: workspace scope could not be established (${cmdRes.value2.message})');
		}
		final cmdLine = BytesPkg.newBuffer(cmdRes.value1).stringValue();
		if (!commandLineMatchesWorkspaceRoot(cmdLine, workspaceRootCandidates(rootDir))) {
			return finish({
				recordFound: true,
				recordPath: recordPath,
				lockWasHeld: lockWasHeld,
				pid: pf.pid,
				executable: exe,
				processWasGone: false,
				signalSent: false,
				quarantinedPath: ""
			},
				'proxy.ForceStopUnverified: refusing to signal pid ${pf.pid} from ${recordPath}: its command line does not reference workspace ${rootDir}, so it may be an unrelated ${exe} process');
		}

		found.value1.signal(SyscallPkg.signal(9));
		Sys.sleep(0.2);
		final qPath = quarantineFile(rootDir, pidName);
		return finish({
			recordFound: true,
			recordPath: recordPath,
			lockWasHeld: lockWasHeld,
			pid: pf.pid,
			executable: exe,
			processWasGone: false,
			signalSent: true,
			quarantinedPath: qPath
		}, null);
	}

	static function advanceStopEpoch(rootDir:String):Null<String> {
		final path = FilepathPkg.join(rootDir, STOP_EPOCH_FILE_NAME);
		final ts = TimePkg.now().utc().format("2006-01-02T15:04:05.999999999Z");
		return switch AtomicFileWriter.writeStringNoSymlink(path, '${ts}\n', 0x180) {
			case AtomicWritten: null;
			case AtomicCreateFailed(msg) | AtomicWriteFailed(msg) | AtomicFinalizeFailed(msg): msg;
		};
	}

	static function quarantineFile(rootDir:String, pidName:String):String {
		final src = FilepathPkg.join(rootDir, pidName);
		final unixSec = Std.int(Date.now().getTime() / 1000.0);
		final dst = FilepathPkg.join(rootDir, quarantineRecordName(pidName, unixSec));
		final err = OsPkg.rename(src, dst);
		return err == null ? dst : "";
	}

	static function resolveRootId(rootDir:String):Null<String> {
		final abs = FilepathPkg.abs(rootDir);
		if (abs.value2 != null)
			return null;
		final resolved = FilepathPkg.evalSymlinks(abs.value1);
		if (resolved.value2 != null)
			return null;
		return sha256HexString(resolved.value1);
	}

	static function readRegularFileBounded(path:String, maxBytes:Int):BoundedFileRead {
		final stat = OsPkg.lstat(path);
		if (stat.value2 != null) {
			if (OsPkg.isNotExist(stat.value2))
				return BoundedFileMissing;
			return BoundedFileError(stat.value2.text());
		}
		if (stat.value1 == null)
			return BoundedFileMissing;
		final info = stat.value1;
		final mode = info.mode();
		if (mode.isSymlink())
			return BoundedFileError('refusing symlink ${path}');
		if (!mode.isRegular())
			return BoundedFileError('not a regular file: ${path}');
		final sizeText = StrconvPkg.formatInt(info.size(), 10);
		if (Int64.compare(Int64.parseString(sizeText), Int64.ofInt(maxBytes)) > 0)
			return BoundedFileError('file exceeds maximum size of ${maxBytes} bytes');
		final read = OsPkg.readFile(path);
		if (read.value2 != null) {
			if (OsPkg.isNotExist(read.value2))
				return BoundedFileMissing;
			return BoundedFileError(read.value2.text());
		}
		if (read.value1.length > maxBytes)
			return BoundedFileError('file exceeds maximum size of ${maxBytes} bytes');
		return BoundedFileBytes(read.value1);
	}

	static function workspaceRootCandidates(rootDir:String):Array<String> {
		final candidates = new Array<String>();
		if (rootDir != "")
			candidates.push(rootDir);
		final abs = FilepathPkg.abs(rootDir);
		if (abs.value2 == null && abs.value1 != "" && candidates.indexOf(abs.value1) < 0)
			candidates.push(abs.value1);
		final base = (abs.value2 == null && abs.value1 != "") ? abs.value1 : rootDir;
		final resolved = FilepathPkg.evalSymlinks(base);
		if (resolved.value2 == null && resolved.value1 != "" && candidates.indexOf(resolved.value1) < 0)
			candidates.push(resolved.value1);
		return candidates;
	}

	static function outcomeMessage(outcome:ProxiedShutdownOutcome):String {
		return switch outcome {
			case ProxiedStopped: "";
			case ProxiedUnverifiable(message): message;
			case ProxiedFailed(message): message;
		};
	}
	#end
}

#if (go || go_output)
private enum BoundedFileRead {
	BoundedFileMissing;
	BoundedFileBytes(bytes:go.NativeSlice<go.NativeByte>);
	BoundedFileError(message:String);
}
#end
