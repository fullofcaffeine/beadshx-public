package beadshx.cli;

import beadshx.cli.ServeRules.SERVE_CONTENT_TYPE_JSON;
import beadshx.cli.ServeRules.SERVE_CONTENT_TYPE_PROBLEM;
import beadshx.cli.ServeRules.SERVE_DEFAULT_CONCURRENCY;
import beadshx.cli.ServeRules.SERVE_MAX_JSON_BODY_BYTES;
import beadshx.cli.ServeRules.SERVE_MAX_LIMIT;
import beadshx.cli.ServeRules.SERVE_MAX_TOKEN_FILE_BYTES;
import beadshx.cli.ServeRules.SERVE_PROJECT_ID_HEADER;
import beadshx.cli.ServeRules.SERVE_SCHEMA_VERSION;
import beadshx.cli.ServeRules.ServeContextInfo;
import beadshx.cli.ServeRules.ServeCursorPosition;
import beadshx.cli.ServeRules.ServeHostPolicy;
import beadshx.cli.ServeRules.ServeProblem;
import beadshx.cli.ServeRules.buildHostPolicy;
import beadshx.cli.ServeRules.checkProjectStamp;
import beadshx.cli.ServeRules.decodeCursorToken;
import beadshx.cli.ServeRules.encodeCursorToken;
import beadshx.cli.ServeRules.extractBearerCredential;
import beadshx.cli.ServeRules.firstUnknownQueryParam;
import beadshx.cli.ServeRules.hashTokenLinesSha256;
import beadshx.cli.ServeRules.hostPolicyAllows;
import beadshx.cli.ServeRules.isJsonContentType;
import beadshx.cli.ServeRules.parseCustomMethodSegment;
import beadshx.cli.ServeRules.parseRawQueryString;
import beadshx.cli.ServeRules.problemAlreadyClaimed;
import beadshx.cli.ServeRules.problemBusy;
import beadshx.cli.ServeRules.problemDbUnavailable;
import beadshx.cli.ServeRules.problemInternal;
import beadshx.cli.ServeRules.problemInvalidArgument;
import beadshx.cli.ServeRules.problemInvalidCursor;
import beadshx.cli.ServeRules.problemNotClaimable;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.ParsedJsonValue;
import beadshx.cli.ServeRules.problemNotFound;
import beadshx.cli.ServeRules.problemUnauthenticated;
import beadshx.cli.ServeRules.problemUnrouted;
import beadshx.cli.ServeRules.renderContextJson;
import beadshx.cli.ServeRules.renderHealthJson;
import beadshx.cli.ServeRules.renderServeProblemJson;
import beadshx.cli.ServeRules.slice1Capabilities;
import beadshx.cli.ServeRules.validateAllowedHost;
import beadshx.cli.ServeRules.validateAuthPosture;
import beadshx.cli.ServeRules.validateBindAddr;
import beadshx.cli.ServeRules.validateClaimActorProblem;
import beadshx.cli.ServeRules.validateIssuePathId;
import beadshx.cli.ServeRules.verifyBearerTokenAgainstDigests;
import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.context.Context;
import beadshx.nativeextern.context.ContextPkg;
import beadshx.nativeextern.errors.Errors;
import beadshx.nativeextern.http.Handler;
import beadshx.nativeextern.http.HttpIoPkg;
import beadshx.nativeextern.http.HttpPkg;
import beadshx.nativeextern.http.Listener;
import beadshx.nativeextern.http.NetListenPkg;
import beadshx.nativeextern.http.Request;
import beadshx.nativeextern.http.ResponseWriter;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.os.Signal;
import beadshx.nativeextern.os.signal.SignalPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.syscall.SyscallPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.Time;
import beadshx.nativeextern.time.TimePkg;
import beadshx.nativeextern.uuid.UuidPkg;
import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.EpicProgress;
import beadshx.store.IssueDependency;
import beadshx.store.IssueDetails;
import beadshx.store.IssueDetailsLookup;
import beadshx.store.IssueDetailsRequest;
import beadshx.store.IssueListItem;
import beadshx.store.IssueListMetadataFilter;
import beadshx.store.IssueListRequest;
import beadshx.store.IssueListTimeFilter;
import beadshx.store.OptionalInt;
import beadshx.store.OptionalIssueInteger;
import beadshx.store.ProxiedSession;
import beadshx.store.ReadyQuery;
import beadshx.store.ReadyRequest;
import beadshx.store.ReadySort;
import beadshx.store.ServerIssueDetailsReader;
import beadshx.store.ServerIssueListReader;
import beadshx.store.ServerReadyReader;
import beadshx.store.ServerSession;
import beadshx.store.ServerSession.ServerRead;
import beadshx.store.SqlClaimWriter;
import beadshx.store.SqlClaimWriter.ClaimConflictInfo;
import beadshx.store.SqlIssueFilter;
import beadshx.store.SqlIssueFilter.IssueListConfigLayers;
import beadshx.store.SqlIssueListReader;
import beadshx.store.StoreResult;
import beadshx.store.uow.ProxiedWriteSession;
import beadshx.store.uow.ServerWriteSession;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
import go.Go;
import go.NativeChan;
import go.Select;
import haxe.Int64;
import haxe.Json;

/** Runtime configuration passed from `ServeCommand` to `ServeHttpServer.listenAndServe`. */
typedef ServeRuntimeConfig = {
	final beadsDir:String;
	final repoRoot:String;
	final database:String;
	final databaseOverride:String;
	final projectId:String;
	final bdVersion:String;
	final doltMode:String;
	final proxiedServer:Bool;
	final nodeId:String;
	final addr:String;
	final allowNonLoopback:Bool;
	final authTokenFile:String;
	final insecureNoAuth:Bool;
	final allowedHosts:Array<String>;
	final configLayers:IssueListConfigLayers;
}

private enum ServeWritePool {
	ServeDirectWrite(session:ServerWriteSession);
	ServeProxiedWrite(session:ProxiedWriteSession);
}

private enum QueryDecode<T> {
	QueryOk(value:T);
	QueryBad(problem:ServeProblem);
}

/**
	Reloading bearer token-file verifier (`internal/httpapi/auth.go`).

	Re-checks file modification time and size at most once per second and
	retains the last valid token digest set if a transient reload error occurs.
**/
@:goNative
private final class TokenFileVerifier {
	static inline final TOKEN_MODTIME_LAYOUT = "2006-01-02T15:04:05.999999999Z";

	final path:String;
	final lock:NativeChan<Int>;
	var digests:Array<String>;
	var lastCheck:Time;
	var lastModText:String;
	var lastSizeText:String;
	final logWarn:String->Void;

	function new(path:String, initialDigests:Array<String>, modText:String, sizeText:String, logWarn:String->Void) {
		this.path = path;
		this.lock = NativeChan.make(1);
		this.lock.send(1);
		this.digests = initialDigests;
		this.lastCheck = TimePkg.now();
		this.lastModText = modText;
		this.lastSizeText = sizeText;
		this.logWarn = logWarn;
	}

	/** Loads and validates `--auth-token-file` at startup (must exist and contain >= 1 token). */
	public static function loadInitial(path:String, logWarn:String->Void):StoreResult<TokenFileVerifier> {
		return switch readTokenFile(path) {
			case Failure(err): Failure(err);
			case Success(loaded):
				if (loaded.digests.length == 0)
					return Failure('--auth-token-file "${path}" contains no tokens (expected one token per non-empty line)');
				Success(new TokenFileVerifier(path, loaded.digests, loaded.modText, loaded.sizeText, logWarn));
		};
	}

	/** Verifies an incoming `Authorization` header value, refreshing the token file when stale. */
	public function verifyHeader(authHeader:String):Bool {
		final currentDigests = maybeReloadAndSnapshot();
		final credential = extractBearerCredential(authHeader);
		if (credential == null)
			return false;
		return verifyBearerTokenAgainstDigests(credential, currentDigests);
	}

	function maybeReloadAndSnapshot():Array<String> {
		var warning:Null<String> = null;
		lock.recv();
		final currentDigests = try {
			warning = maybeReloadLocked();
			digests;
		} catch (e:haxe.Exception) {
			lock.send(1);
			throw e;
		};
		lock.send(1);
		if (warning != null)
			logWarn(warning);
		return currentDigests;
	}

	function maybeReloadLocked():Null<String> {
		final elapsed = TimePkg.since(lastCheck);
		final oneSec = TimePkg.parseDuration("1s").value1;
		if (elapsed.seconds() < oneSec.seconds())
			return null;
		lastCheck = TimePkg.now();
		final stat = OsPkg.lstat(path);
		if (stat.value2 != null || stat.value1 == null)
			return 'bd serve: token-file reload warning: stat failed; keeping previous token set\n';
		final info = stat.value1;
		final mode = info.mode();
		if (mode.isSymlink() || !mode.isRegular())
			return 'bd serve: token-file reload warning: auth token file is not a regular file; keeping previous token set\n';
		final curSizeText = StrconvPkg.formatInt(info.size(), 10);
		final curModText = info.modTime().utc().format(TOKEN_MODTIME_LAYOUT);
		if (curSizeText == lastSizeText && curModText == lastModText)
			return null;
		var warning:Null<String> = null;
		switch readTokenFile(path) {
			case Failure(err):
				warning = 'bd serve: token-file reload warning: $err; keeping previous token set\n';
			case Success(loaded):
				if (loaded.digests.length == 0) {
					warning = 'bd serve: token-file reload warning: file is empty; keeping previous token set\n';
				} else {
					digests = loaded.digests;
					lastModText = loaded.modText;
					lastSizeText = loaded.sizeText;
				}
		}
		return warning;
	}

	static function readTokenFile(path:String):StoreResult<{digests:Array<String>, modText:String, sizeText:String}> {
		final stat = OsPkg.lstat(path);
		if (stat.value2 != null || stat.value1 == null)
			return Failure('open auth token file "${path}": ${stat.value2 != null ? stat.value2.text() : "not found"}');
		final info = stat.value1;
		final mode = info.mode();
		if (mode.isSymlink())
			return Failure('auth token file "${path}" is a symbolic link');
		if (info.isDir())
			return Failure('auth token file "${path}" is a directory');
		if (!mode.isRegular())
			return Failure('auth token file "${path}" is not a regular file');
		final sizeText = StrconvPkg.formatInt(info.size(), 10);
		if (Int64.compare(Int64.parseString(sizeText), Int64.ofInt(SERVE_MAX_TOKEN_FILE_BYTES)) > 0)
			return Failure('auth token file "${path}" exceeds maximum size of ${SERVE_MAX_TOKEN_FILE_BYTES} bytes');
		final read = OsPkg.readFile(path);
		if (read.value2 != null)
			return Failure('read auth token file "${path}": ${read.value2.text()}');
		if (read.value1.length > SERVE_MAX_TOKEN_FILE_BYTES)
			return Failure('auth token file "${path}" exceeds maximum size of ${SERVE_MAX_TOKEN_FILE_BYTES} bytes');
		final content = BytesPkg.newBuffer(read.value1).stringValue();
		return Success({
			digests: hashTokenLinesSha256(content),
			modText: info.modTime().utc().format(TOKEN_MODTIME_LAYOUT),
			sizeText: sizeText
		});
	}
}

/**
	CGO-free Go-native HTTP server for `bd serve` Slice 1 (`cmd/bd/serve.go`,
	`internal/httpapi/{server,auth,routes,handlers,reads,claim}.go`).

	Hosts:
	- `GET /healthz`
	- `GET /v0/beads/context`
	- `GET /v0/beads/ready`
	- `GET /v0/beads/issues`
	- `GET /v0/beads/issues/{id}`
	- `POST /v0/beads/issues/{id}:claim`

	Enforces DNS-rebinding `Host` allowlist, reloading Bearer token file auth,
	optional `Bd-Project-Id` stamp verification, 16-slot database semaphore,
	RFC 9457 `application/problem+json` errors, and graceful `SIGINT`/`SIGTERM`/
	`SIGHUP` shutdown over CGO-free MySQL read + write pools.
**/
@:goNative
final class ServeHttpServer {
	static inline final MAX_HEADER_BYTES = 65536;
	static inline final POOL_MAX_OPEN = 20;
	static inline final POOL_MAX_IDLE = 16;

	/**
		Validates configuration, opens live MySQL read + write sessions, binds the
		TCP listener, serves Slice 1 HTTP routes until `SIGINT`/`SIGTERM`/`SIGHUP`,
		and drains cleanly before closing database pools.
	**/
	public static function listenAndServe(cfg:ServeRuntimeConfig, writeStdout:String->Void, writeStderr:String->Void):StoreResult<Bool> {
		final bind = switch validateBindAddr(cfg.addr, cfg.allowNonLoopback) {
			case Failure(err): return Failure(err);
			case Success(v): v;
		};
		final hasTokenFile = cfg.authTokenFile != "";
		switch validateAuthPosture(cfg.allowNonLoopback, hasTokenFile, cfg.insecureNoAuth) {
			case Failure(err):
				return Failure(err);
			case Success(_):
		}
		final validatedAllowedHosts = new Array<String>();
		for (host in cfg.allowedHosts) {
			switch validateAllowedHost(host) {
				case Failure(err):
					return Failure(err);
				case Success(clean):
					validatedAllowedHosts.push(clean);
			}
		}

		var verifier:Null<TokenFileVerifier> = null;
		if (hasTokenFile) {
			switch TokenFileVerifier.loadInitial(cfg.authTokenFile, writeStderr) {
				case Failure(err):
					return Failure(err);
				case Success(v):
					verifier = v;
			}
		}

		final hostPolicy = buildHostPolicy(bind, validatedAllowedHosts);

		// Open read session (direct or proxied, CGO-free).
		final readSession = if (cfg.proxiedServer) {
			switch ProxiedSession.open(cfg.beadsDir, cfg.databaseOverride) {
				case ServerSessionUnavailable(msg, _): return Failure(msg);
				case ServerSessionOpened(session, _): session;
			};
		} else {
			switch ServerSession.open(cfg.beadsDir, true, cfg.databaseOverride) {
				case ServerSessionUnavailable(msg, _): return Failure(msg);
				case ServerSessionOpened(session, _): session;
			};
		};

		// Open write session (direct or proxied, CGO-free).
		final writePool = if (cfg.proxiedServer) {
			switch ProxiedWriteSession.open(cfg.beadsDir, cfg.databaseOverride) {
				case Failure(err):
					readSession.close();
					return Failure(err);
				case Success(ws):
					ws.setPoolLimits(POOL_MAX_OPEN, POOL_MAX_IDLE, "5m", "1h");
					ServeProxiedWrite(ws);
			};
		} else {
			switch ServerWriteSession.open(cfg.beadsDir, cfg.databaseOverride, true, false) {
				case Failure(err):
					readSession.close();
					return Failure(err);
				case Success(ws):
					ws.setPoolLimits(POOL_MAX_OPEN, POOL_MAX_IDLE, "5m", "1h");
					ServeDirectWrite(ws);
			};
		};

		final listened = NetListenPkg.listen("tcp", cfg.addr);
		if (listened.value2 != null || listened.value1 == null) {
			closePools(readSession, writePool);
			return Failure('listen ${cfg.addr}: ${listened.value2 != null ? listened.value2.text() : "failed"}');
		}
		final listener = listened.value1;
		final boundAddr = listener.addr().stringValue();

		final contextInfo:ServeContextInfo = {
			bdVersion: cfg.bdVersion,
			backend: "dolt",
			doltMode: cfg.doltMode,
			database: readSession.config.database != "" ? readSession.config.database : cfg.database,
			beadsDir: cfg.beadsDir,
			repoRoot: cfg.repoRoot,
			projectId: cfg.projectId,
			schemaVersion: SERVE_SCHEMA_VERSION,
			capabilities: slice1Capabilities()
		};

		final semaphore:NativeChan<Int> = NativeChan.make(SERVE_DEFAULT_CONCURRENCY);
		final mux = buildMux(cfg, contextInfo, hostPolicy, verifier, readSession, writePool, semaphore);

		final server = new ServeHttpServerNative();
		server.addr = boundAddr;
		server.handler = mux;
		server.readHeaderTimeout = TimePkg.parseDuration("5s").value1;
		server.readTimeout = TimePkg.parseDuration("30s").value1;
		server.writeTimeout = TimePkg.parseDuration("30s").value1;
		server.idleTimeout = TimePkg.parseDuration("120s").value1;
		server.maxHeaderBytes = MAX_HEADER_BYTES;

		// Startup stdout line (machine-readable bound address) + stderr diagnostics.
		writeStdout('bd serve: listening on http://${boundAddr}\n');
		final authMode = hasTokenFile ? "bearer" : (cfg.insecureNoAuth ? "insecure-no-auth" : "none");
		writeStderr('bd serve: ready addr=${boundAddr} mode=${cfg.doltMode} auth=${authMode} allowed_hosts=${hostPolicy.label} concurrency=${SERVE_DEFAULT_CONCURRENCY}\n');

		final signals:NativeChan<Signal> = NativeChan.make(2);
		final done:NativeChan<Int> = NativeChan.make(1);
		final shutdownDone:NativeChan<Int> = NativeChan.make(1);
		SignalPkg.notify(signals, OsPkg.interrupt, SyscallPkg.sigterm, ServeSignalPkg.sighup);

		Go.spawn(() -> {
			Select.run(recvDiscard(signals, () -> {
				writeStderr("bd serve: shutting down...\n");
				final drain = ContextPkg.withTimeout(ContextPkg.background(), TimePkg.parseDuration("20s").value1);
				final shutdownErr = server.shutdown(drain.context);
				drain.cancel();
				if (shutdownErr != null)
					server.close();
				shutdownDone.send(1);
			}), recvDiscard(done, () -> {
				shutdownDone.send(1);
			}));
		});

		final serveErr = server.serve(listener);
		SignalPkg.stop(signals);
		Select.run(send(done, 1, () -> {}), onDefault(() -> {}));
		if (serveErr != null && Errors.matches(serveErr, HttpPkg.errServerClosed))
			shutdownDone.recv();
		closePools(readSession, writePool);

		if (serveErr != null && !Errors.matches(serveErr, HttpPkg.errServerClosed))
			return Failure('http serve failed: ${serveErr.text()}');
		return Success(true);
	}

	static function closePools(readSession:ServerSession, writePool:ServeWritePool):Void {
		readSession.close();
		switch writePool {
			case ServeDirectWrite(ws):
				ws.close();
			case ServeProxiedWrite(ws):
				ws.close();
		}
	}

	static function buildMux(cfg:ServeRuntimeConfig, contextInfo:ServeContextInfo, hostPolicy:ServeHostPolicy, verifier:Null<TokenFileVerifier>,
			readSession:ServerSession, writePool:ServeWritePool, semaphore:NativeChan<Int>):beadshx.nativeextern.http.Handler {
		final mux = HttpPkg.newServeMux();

		// GET /healthz (auth-exempt, project-exempt, semaphore-exempt)
		mux.handleFunc("GET /healthz", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			if (!enforceNoQuery(w, r, reqId))
				return;
			writeJsonBody(w, 200, renderHealthJson());
		});

		// GET /v0/beads/context (auth-enforced, project-exempt, semaphore-exempt)
		mux.handleFunc("GET /v0/beads/context", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			if (!enforceAuth(w, r, verifier, reqId))
				return;
			if (!enforceNoQuery(w, r, reqId))
				return;
			writeJsonBody(w, 200, renderContextJson(contextInfo));
		});

		// GET /v0/beads/ready
		mux.handleFunc("GET /v0/beads/ready", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			if (!enforceAuth(w, r, verifier, reqId))
				return;
			if (!enforceProject(w, r, cfg.projectId, reqId))
				return;
			withSemaphore(w, semaphore, reqId, () -> handleReady(w, r, cfg, readSession, reqId));
		});

		// GET /v0/beads/issues
		mux.handleFunc("GET /v0/beads/issues", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			if (!enforceAuth(w, r, verifier, reqId))
				return;
			if (!enforceProject(w, r, cfg.projectId, reqId))
				return;
			withSemaphore(w, semaphore, reqId, () -> handleListIssues(w, r, cfg, readSession, reqId));
		});

		// GET /v0/beads/issues/{id}
		mux.handleFunc("GET /v0/beads/issues/{id}", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			if (!enforceAuth(w, r, verifier, reqId))
				return;
			if (!enforceProject(w, r, cfg.projectId, reqId))
				return;
			withSemaphore(w, semaphore, reqId, () -> handleGetIssue(w, r, readSession, reqId));
		});

		// POST /v0/beads/issues/{idop} (custom-method dispatcher; Slice 1 supports :claim)
		mux.handleFunc("POST /v0/beads/issues/{idop}", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			final matched = parseCustomMethodSegment(r.pathValue("idop"));
			switch matched {
				case CustomMethodUnrouted:
					// Unknown custom-method suffix gets 404 before auth (matches internal/httpapi/routes.go).
					writeProblem(w, problemUnrouted(reqId));
				case CustomMethodInvalidId:
					if (!enforceAuth(w, r, verifier, reqId))
						return;
					if (!enforceProject(w, r, cfg.projectId, reqId))
						return;
					writeProblem(w, problemNotFound(reqId));
				case CustomMethodClaim(issueId):
					if (!enforceAuth(w, r, verifier, reqId))
						return;
					if (!enforceProject(w, r, cfg.projectId, reqId))
						return;
					withSemaphore(w, semaphore, reqId, () -> handleClaim(w, r, cfg, writePool, issueId, reqId));
			}
		});

		// Catch-all for unrouted paths
		mux.handleFunc("/", (w, r) -> {
			final reqId = beginResponse(w);
			if (!enforceHost(w, r, hostPolicy, reqId))
				return;
			writeProblem(w, problemUnrouted(reqId));
		});

		return mux;
	}

	static function handleReady(w:ResponseWriter, r:Request, cfg:ServeRuntimeConfig, readSession:ServerSession, reqId:String):Void {
		final q = parseRawQueryString(r.url != null ? r.url.rawQuery : "");
		final known = [
			"assignee",
			"unassigned",
			"type",
			"exclude_type",
			"label",
			"label_any",
			"exclude_label",
			"label_pattern",
			"label_regex",
			"priority",
			"parent",
			"metadata_field",
			"has_metadata_key",
			"include_ephemeral",
			"include_deferred",
			"sort",
			"limit",
			"brief"
		];
		final unknown = firstUnknownQueryParam(q, known);
		if (unknown != null) {
			writeProblem(w, problemInvalidArgument(unknown, "unknown_parameter", "unknown query parameter", reqId));
			return;
		}
		final assignee = switch singleStr(q, "assignee", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final unassigned = switch optBool(q, "unassigned", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final issueType = switch singleStr(q, "type", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final labelPattern = switch singleStr(q, "label_pattern", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final labelRegex = switch singleStr(q, "label_regex", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final parentId = switch singleStr(q, "parent", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final hasMetaKey = switch singleStr(q, "has_metadata_key", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeEphemeral = switch optBool(q, "include_ephemeral", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeDeferred = switch optBool(q, "include_deferred", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final brief = switch optBool(q, "brief", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final priority = switch optInt(q, "priority", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final limit = switch optLimit(q, reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final sortRaw = switch singleStr(q, "sort", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final sortPolicy = switch (sortRaw == "" ? "priority" : sortRaw) {
			case "priority": ReadySort.Priority;
			case "hybrid": ReadySort.Hybrid;
			case "oldest": ReadySort.Oldest;
			case other:
				writeProblem(w, problemInvalidArgument("sort", "invalid_value", 'invalid sort policy "$other"', reqId));
				return;
		};
		final metaFields = switch parseMetaFields(q, "metadata_field", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		if (cfg.allowNonLoopback) {
			switch limit {
				case IntPresent(0):
					writeProblem(w, problemInvalidArgument("limit", "invalid_value", "unlimited reads are loopback-only; pass an explicit limit", reqId));
					return;
				case IntPresent(v) if (v > SERVE_MAX_LIMIT):
					writeProblem(w, problemInvalidArgument("limit", "invalid_value", 'limit exceeds maximum of $SERVE_MAX_LIMIT on non-loopback binds', reqId));
					return;
				case _:
			}
		}

		final req:ReadyRequest = {
			issueType: issueType,
			assignee: assignee,
			unassigned: unassigned,
			labels: multiStr(q, "label"),
			labelsAny: multiStr(q, "label_any"),
			excludeLabels: multiStr(q, "exclude_label"),
			labelPattern: labelPattern,
			labelRegex: labelRegex,
			priority: priority,
			parentId: parentId,
			moleculeType: "",
			includeDeferred: includeDeferred,
			includeEphemeral: includeEphemeral,
			excludeTypes: multiStr(q, "exclude_type"),
			metadataFields: metaFields,
			hasMetadataKey: hasMetaKey,
			sort: sortPolicy,
			limit: limit,
			offset: IntAbsent,
			brief: brief,
			maxRows: IntAbsent,
			maxRowsSource: ""
		};

		switch ServerReadyReader.readFromSession(readSession, r.context(), req, ReadyQuery.ReadyWorkWithCounts) {
			case ReadyFailure(message):
				writeReadFailure(w, message, reqId);
			case ReadyRowLimitExceeded(found, _, cap):
				writeProblem(w, problemInvalidArgument("limit", "invalid_value", 'query returned $found rows (limit $cap)', reqId));
			case ReadySuccess(outcome):
				final itemsJson = [for (item in outcome.page.items) encodeIssueListItemJson(item)];
				writeJsonBody(w, 200, '{"items":[${itemsJson.join(",")}],"has_more":${outcome.page.hasMore ? "true" : "false"}}\n');
		}
	}

	static function handleListIssues(w:ResponseWriter, r:Request, cfg:ServeRuntimeConfig, readSession:ServerSession, reqId:String):Void {
		final q = parseRawQueryString(r.url != null ? r.url.rawQuery : "");
		final known = [
			"status",
			"type",
			"assignee",
			"label",
			"label_any",
			"exclude_label",
			"parent",
			"brief",
			"all",
			"include_templates",
			"include_gates",
			"include_infra",
			"include_ephemeral",
			"created_before",
			"created_after",
			"metadata_field",
			"has_metadata_key",
			"limit",
			"cursor"
		];
		final unknown = firstUnknownQueryParam(q, known);
		if (unknown != null) {
			writeProblem(w, problemInvalidArgument(unknown, "unknown_parameter", "unknown query parameter", reqId));
			return;
		}
		final issueType = switch singleStr(q, "type", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final assignee = switch singleStr(q, "assignee", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final parentId = switch singleStr(q, "parent", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final hasMetaKey = switch singleStr(q, "has_metadata_key", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final createdAfter = switch singleStr(q, "created_after", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final createdBefore = switch singleStr(q, "created_before", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final cursorRaw = switch singleStr(q, "cursor", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final brief = switch optBool(q, "brief", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final allFlag = switch optBool(q, "all", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeTemplates = switch optBool(q, "include_templates", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeGates = switch optBool(q, "include_gates", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeInfra = switch optBool(q, "include_infra", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeEphemeral = switch optBool(q, "include_ephemeral", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final limit = switch optLimit(q, reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final metaFields = switch parseMetaFields(q, "metadata_field", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		var cursorPos:Null<ServeCursorPosition> = null;
		var cursorUpperBound = "";
		if (cursorRaw != "") {
			final decoded = decodeCursorToken(cursorRaw);
			if (decoded == null) {
				writeProblem(w, problemInvalidCursor(reqId));
				return;
			}
			final parsedCursorTime = TimePkg.parse("2006-01-02T15:04:05.999999999Z07:00", decoded.createdAt);
			if (parsedCursorTime.value2 != null) {
				writeProblem(w, problemInvalidCursor(reqId));
				return;
			}
			final oneSec = TimePkg.parseDuration("1s").value1;
			cursorUpperBound = parsedCursorTime.value1.utc().truncate(oneSec).add(oneSec).format("2006-01-02T15:04:05Z07:00");
			cursorPos = decoded;
		}
		if (cfg.allowNonLoopback && limit.match(IntPresent(0))) {
			writeProblem(w, problemInvalidArgument("limit", "invalid_value", "unlimited reads are loopback-only; pass an explicit limit", reqId));
			return;
		}
		final requestedLimit = switch limit {
			case IntAbsent: 50;
			case IntPresent(v): v;
		};
		if (cfg.allowNonLoopback && requestedLimit > SERVE_MAX_LIMIT) {
			writeProblem(w, problemInvalidArgument("limit", "invalid_value", 'limit exceeds maximum of $SERVE_MAX_LIMIT on non-loopback binds', reqId));
			return;
		}

		final timeFilters = new Array<IssueListTimeFilter>();
		if (createdAfter != "")
			timeFilters.push(CreatedAfter(createdAfter));
		var effectiveCreatedBefore = createdBefore;
		if (cursorUpperBound != "") {
			if (effectiveCreatedBefore == "" || SqlIssueListReader.compareTimes(cursorUpperBound, effectiveCreatedBefore) < 0)
				effectiveCreatedBefore = cursorUpperBound;
		}
		if (effectiveCreatedBefore != "")
			timeFilters.push(CreatedBefore(effectiveCreatedBefore));

		// Bound SQL fetch size even during cursor pagination so non-loopback requests
		// can never force an unbounded full-table SQL scan into memory.
		final queryLimit = if (cursorPos != null) {
			if (cfg.allowNonLoopback) {
				final bounded = requestedLimit + 256;
				bounded < SERVE_MAX_LIMIT ? bounded : SERVE_MAX_LIMIT;
			} else if (requestedLimit == 0) {
				0;
			} else {
				final bounded = requestedLimit + 256;
				bounded < SERVE_MAX_LIMIT ? SERVE_MAX_LIMIT : bounded;
			}
		} else {
			requestedLimit > 0 ? requestedLimit : 0;
		};

		var excludeTypes = new Array<String>();
		if (includeEphemeral && !includeInfra) {
			final infraTypes = switch readSession.read(r.context(),
				(context, transaction) -> SqlIssueFilter.loadInfraTypes(context, transaction, cfg.configLayers)) {
				case ServerReadFinished(value, cleanup) if (cleanup.length == 0): value;
				case ServerReadFinished(_, _) | ServerReadNotStarted(_, _): SqlIssueFilter.fallbackInfraTypes([], cfg.configLayers);
			};
			if (issueType == "" || infraTypes.indexOf(issueType) < 0)
				excludeTypes = infraTypes;
		}

		final req:IssueListRequest = {
			status: multiStr(q, "status").join(","),
			issueType: issueType,
			assignee: assignee,
			titleSearch: "",
			specPrefix: "",
			idFilter: "",
			labels: multiStr(q, "label"),
			labelsAny: multiStr(q, "label_any"),
			excludeLabels: multiStr(q, "exclude_label"),
			labelPattern: "",
			labelRegex: "",
			titleContains: "",
			descriptionContains: "",
			notesContains: "",
			externalContains: "",
			externalRef: "",
			timeFilters: timeFilters,
			priority: IntAbsent,
			priorityMin: IntAbsent,
			priorityMax: IntAbsent,
			all: allFlag,
			ready: false,
			noAssignee: false,
			noLabels: false,
			emptyDescription: false,
			skipLabels: false,
			brief: brief,
			pinned: false,
			noPinned: false,
			includeTemplates: includeTemplates,
			includeGates: includeGates,
			includeInfra: includeInfra || includeEphemeral,
			excludeTypes: excludeTypes,
			parentId: parentId,
			noParent: false,
			moleculeType: "",
			wispType: "",
			deferred: false,
			overdue: false,
			metadataFields: metaFields,
			hasMetadataKey: hasMetaKey,
			format: "",
			sortBy: "created",
			reverse: false,
			limit: queryLimit > 0 ? IntPresent(queryLimit) : IntPresent(0),
			offset: IntAbsent,
			maxRows: IntAbsent,
			maxRowsSource: "",
			skipCounts: false,
			blockingAnnotations: false,
			readyQuery: ReadyQuery.ReadyWorkWithCounts
		};

		switch ServerIssueListReader.readListFromSession(readSession, r.context(), req, queryLimit, cfg.configLayers) {
			case ListFailure(message):
				writeReadFailure(w, message, reqId);
			case ListRowLimitExceeded(found, _, cap):
				writeProblem(w, problemInvalidArgument("limit", "invalid_value", 'query returned $found rows (limit $cap)', reqId));
			case ListSuccess(page):
				var filtered = page.items;
				if (cursorPos != null) {
					final afterCursor = new Array<IssueListItem>();
					for (item in filtered) {
						final cmp = SqlIssueListReader.compareTimes(item.createdAt, cursorPos.createdAt);
						if (cmp < 0 || (cmp == 0 && item.id > cursorPos.id))
							afterCursor.push(item);
					}
					filtered = afterCursor;
				}
				var hasMore = page.hasMore;
				if (requestedLimit > 0 && filtered.length > requestedLimit) {
					hasMore = true;
					filtered = filtered.slice(0, requestedLimit);
				}
				final itemsJson = [for (item in filtered) encodeIssueListItemJson(item)];
				final fields = ['"items":[${itemsJson.join(",")}]', '"has_more":${hasMore ? "true" : "false"}'];
				if (hasMore && filtered.length > 0) {
					final last = filtered[filtered.length - 1];
					final nextCursor = encodeCursorToken(last.createdAt, last.id);
					if (nextCursor != "")
						fields.push('"next_cursor":${Json.stringify(nextCursor)}');
				}
				writeJsonBody(w, 200, '{${fields.join(",")}}\n');
		}
	}

	static function handleGetIssue(w:ResponseWriter, r:Request, readSession:ServerSession, reqId:String):Void {
		final q = parseRawQueryString(r.url != null ? r.url.rawQuery : "");
		final known = ["include_comments", "include_dependents", "brief_deps"];
		final unknown = firstUnknownQueryParam(q, known);
		if (unknown != null) {
			writeProblem(w, problemInvalidArgument(unknown, "unknown_parameter", "unknown query parameter", reqId));
			return;
		}
		final includeComments = switch optBool(q, "include_comments", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final includeDependents = switch optBool(q, "include_dependents", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final briefDeps = switch optBool(q, "brief_deps", reqId) {
			case QueryBad(p):
				writeProblem(w, p);
				return;
			case QueryOk(v): v;
		};
		final id = r.pathValue("id");
		if (!validateIssuePathId(id)) {
			writeProblem(w, problemNotFound(reqId));
			return;
		}
		final req:IssueDetailsRequest = {
			includeDependents: includeDependents,
			includeComments: includeComments,
			briefDependencies: briefDeps
		};
		switch ServerIssueDetailsReader.readFromSession(readSession, r.context(), id, req) {
			case Failure(message):
				writeReadFailure(w, message, reqId);
			case Success(DetailsMissing):
				writeProblem(w, problemNotFound(reqId));
			case Success(DetailsFound(details)):
				writeJsonBody(w, 200, '${encodeIssueDetailsJson(details)}\n');
		}
	}

	static function handleClaim(w:ResponseWriter, r:Request, cfg:ServeRuntimeConfig, writePool:ServeWritePool, issueId:String, reqId:String):Void {
		if (!enforceNoQuery(w, r, reqId))
			return;
		if (!isJsonContentType(r.header.get("Content-Type"))) {
			writeProblem(w, problemInvalidArgument("Content-Type", "invalid_value", 'this operation accepts $SERVE_CONTENT_TYPE_JSON only', reqId));
			return;
		}
		if (r.body == null) {
			writeProblem(w, problemInvalidArgument(null, "invalid_value", "request body must be a JSON object", reqId));
			return;
		}
		final maxPlusOne = StrconvPkg.parseInt(Std.string(SERVE_MAX_JSON_BODY_BYTES + 1), 10, 64).value1;
		final limited = HttpIoPkg.limitReader(r.body, maxPlusOne);
		final readRes = HttpIoPkg.readAll(limited);
		if (readRes.value2 != null) {
			writeProblem(w, problemInvalidArgument(null, "invalid_value", "request body must be a JSON object", reqId));
			return;
		}
		if (readRes.value1.length > SERVE_MAX_JSON_BODY_BYTES) {
			writeProblem(w, problemInvalidArgument(null, "invalid_value", 'request body is larger than $SERVE_MAX_JSON_BODY_BYTES bytes', reqId));
			return;
		}
		final rawBody = BytesPkg.newBuffer(readRes.value1).stringValue();
		final fields = switch JsonValue.parseTyped(goTrimSpace(rawBody)) {
			case ObjectValue(members): members;
			case _:
				writeProblem(w, problemInvalidArgument(null, "invalid_value", "request body must be a JSON object", reqId));
				return;
		};
		final unknownFields = [for (f in fields) if (f.key != "actor") f.key];
		if (unknownFields.length > 0) {
			unknownFields.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
			writeProblem(w,
				problemInvalidArgument(unknownFields[0], "unknown_parameter", "this operation's request body carries `actor` and nothing else", reqId));
			return;
		}
		final actorNode = JsonValue.objectField(fields, "actor");
		if (actorNode == null) {
			writeProblem(w, problemInvalidArgument("actor", "invalid_value", "`actor` is required", reqId));
			return;
		}
		final rawActor = switch actorNode {
			case StringValue(v): v;
			case _:
				writeProblem(w, problemInvalidArgument("actor", "invalid_value", "`actor` must be a string", reqId));
				return;
		};
		final validated = validateClaimActorProblem(rawActor, reqId);
		if (validated.problem != null || validated.trimmed == null) {
			writeProblem(w, validated.problem != null ? validated.problem : problemInternal(reqId));
			return;
		}
		final actor = validated.trimmed;
		final commitMsg = 'bd: claim $issueId by $actor';

		var conflictInfo:Null<ClaimConflictInfo> = null;
		final txResult:UnitOfWorkResult<beadshx.store.SqlClaimWriter.ClaimTxResult> = switch writePool {
			case ServeDirectWrite(ws):
				ws.runTx(tx -> {
					conflictInfo = null;
					return SqlClaimWriter.claimIssueInTx(tx, issueId, actor, cfg.nodeId, true, commitMsg, null, null, cfg.beadsDir,
						info -> conflictInfo = info);
				}, r.context());
			case ServeProxiedWrite(ws):
				ws.runTx(tx -> {
					conflictInfo = null;
					return SqlClaimWriter.claimIssueInTx(tx, issueId, actor, cfg.nodeId, true, commitMsg, null, null, cfg.beadsDir,
						info -> conflictInfo = info);
				}, r.context());
		};

		switch txResult {
			case UoWCommitted(res, _, _):
				final alreadyClaimed = !res.changed;
				final body = '{"issue":${encodeIssueListItemJson(res.issue)},"already_claimed":${alreadyClaimed ? "true" : "false"}}\n';
				writeJsonBody(w, 200, body);
			case UoWFailed(failure):
				switch failure.kind {
					case NotFound:
						writeProblem(w, problemNotFound(reqId));
					case ValidationFailed:
						writeProblem(w, problemInvalidArgument("actor", "invalid_value", failure.message, reqId));
					case CallbackFailed:
						if (conflictInfo != null) {
							var statusOpt:Null<String> = null;
							if (conflictInfo.status != "")
								statusOpt = conflictInfo.status;
							if (conflictInfo.alreadyClaimed) {
								var assigneeOpt:Null<String> = null;
								if (conflictInfo.assignee != "")
									assigneeOpt = conflictInfo.assignee;
								writeProblem(w, problemAlreadyClaimed(conflictInfo.message, assigneeOpt, reqId, statusOpt));
							} else {
								writeProblem(w, problemNotClaimable(conflictInfo.message, statusOpt, reqId));
							}
						} else {
							final lower = failure.message.toLowerCase();
							if (lower.indexOf("already claimed") >= 0 || lower.indexOf("already assigned") >= 0) {
								writeProblem(w, problemAlreadyClaimed(failure.message, null, reqId));
							} else {
								writeProblem(w, problemNotClaimable(failure.message, null, reqId));
							}
						}
					case StorageError | StoreClosed | Cancelled:
						writeProblem(w, problemDbUnavailable(reqId));
					case _:
						writeProblem(w, problemInternal(reqId));
				}
		}
	}

	static function beginResponse(w:ResponseWriter):String {
		final reqId = UuidPkg.newString();
		w.header().set("Cache-Control", "no-store");
		return reqId;
	}

	static function enforceHost(w:ResponseWriter, r:Request, policy:ServeHostPolicy, reqId:String):Bool {
		if (hostPolicyAllows(policy, r.host))
			return true;
		writeProblem(w, problemInvalidArgument("Host", "invalid_value", "Host header is not in this server's allowlist", reqId));
		return false;
	}

	static function enforceAuth(w:ResponseWriter, r:Request, verifier:Null<TokenFileVerifier>, reqId:String):Bool {
		if (verifier == null)
			return true;
		if (verifier.verifyHeader(r.header.get("Authorization")))
			return true;
		writeProblem(w, problemUnauthenticated(reqId));
		return false;
	}

	static function enforceProject(w:ResponseWriter, r:Request, serverProjectId:String, reqId:String):Bool {
		return switch checkProjectStamp(r.header.get(SERVE_PROJECT_ID_HEADER), serverProjectId, reqId) {
			case ProjectStampAllowed: true;
			case ProjectStampRejected(problem):
				writeProblem(w, problem);
				false;
		};
	}

	static function enforceNoQuery(w:ResponseWriter, r:Request, reqId:String):Bool {
		final q = parseRawQueryString(r.url != null ? r.url.rawQuery : "");
		final offender = firstUnknownQueryParam(q, []);
		if (offender == null)
			return true;
		writeProblem(w, problemInvalidArgument(offender, "unknown_parameter", "this operation takes no query parameters", reqId));
		return false;
	}

	static function withSemaphore(w:ResponseWriter, semaphore:NativeChan<Int>, reqId:String, body:() -> Void):Void {
		var acquired = false;
		Select.run(send(semaphore, 1, () -> {
			acquired = true;
		}), onDefault(() -> {
			acquired = false;
		}));
		if (!acquired) {
			writeProblem(w, problemBusy(reqId));
			return;
		}
		var failed = false;
		try {
			body();
		} catch (e:haxe.Exception) {
			failed = true;
		}
		Select.run(recvDiscard(semaphore, () -> {}), onDefault(() -> {}));
		if (failed && w.header().get("Content-Type") == "")
			writeProblem(w, problemInternal(reqId));
	}

	static function writeJsonBody(w:ResponseWriter, status:Int, body:String):Void {
		w.header().set("Content-Type", SERVE_CONTENT_TYPE_JSON);
		w.writeHeader(status);
		w.write(BytesPkg.newBufferString(body).bytes());
	}

	static function writeProblem(w:ResponseWriter, problem:ServeProblem):Void {
		w.header().set("Content-Type", SERVE_CONTENT_TYPE_PROBLEM);
		if (problem.wwwAuthenticate != null && problem.wwwAuthenticate != "")
			w.header().set("WWW-Authenticate", problem.wwwAuthenticate);
		if (problem.retryAfterSeconds != null && problem.retryAfterSeconds > 0)
			w.header().set("Retry-After", Std.string(problem.retryAfterSeconds));
		w.writeHeader(problem.status);
		w.write(BytesPkg.newBufferString(renderServeProblemJson(problem)).bytes());
	}

	static function writeReadFailure(w:ResponseWriter, message:String, reqId:String):Void {
		if (StringTools.startsWith(message, "invalid status ")) {
			writeProblem(w, problemInvalidArgument("status", "invalid_value", message, reqId));
		} else if (StringTools.startsWith(message, "invalid issue type ")) {
			writeProblem(w, problemInvalidArgument("type", "invalid_value", message, reqId));
		} else if (StringTools.startsWith(message, "invalid sort policy ")) {
			writeProblem(w, problemInvalidArgument("sort", "invalid_value", message, reqId));
		} else if (StringTools.startsWith(message, "invalid metadata field key")) {
			writeProblem(w, problemInvalidArgument("metadata_field", "invalid_value", message, reqId));
		} else if (StringTools.startsWith(message, "invalid metadata key filter")) {
			writeProblem(w, problemInvalidArgument("has_metadata_key", "invalid_value", message, reqId));
		} else {
			final lower = message.toLowerCase();
			if (lower.indexOf("connection refused") >= 0
				|| lower.indexOf("timeout") >= 0
				|| lower.indexOf("deadlock") >= 0
				|| lower.indexOf("bad connection") >= 0) {
				writeProblem(w, problemDbUnavailable(reqId));
			} else {
				writeProblem(w, problemInternal(reqId));
			}
		}
	}

	static function singleStr(q:Map<String, Array<String>>, name:String, reqId:String):QueryDecode<String> {
		final vals = q.get(name);
		if (vals == null || vals.length == 0)
			return QueryOk("");
		if (vals.length > 1)
			return QueryBad(problemInvalidArgument(name, "invalid_value", "this parameter takes a single value", reqId));
		return QueryOk(vals[0]);
	}

	static function multiStr(q:Map<String, Array<String>>, name:String):Array<String> {
		final vals = q.get(name);
		return vals == null ? [] : vals;
	}

	static function optBool(q:Map<String, Array<String>>, name:String, reqId:String):QueryDecode<Bool> {
		return switch singleStr(q, name, reqId) {
			case QueryBad(p): QueryBad(p);
			case QueryOk(""): QueryOk(false);
			case QueryOk(raw):
				switch raw.toLowerCase() {
					case "1" | "t" | "true": QueryOk(true);
					case "0" | "f" | "false": QueryOk(false);
					case _: QueryBad(problemInvalidArgument(name, "invalid_value", '${Json.stringify(raw)} is not a boolean', reqId));
				}
		};
	}

	static function optInt(q:Map<String, Array<String>>, name:String, reqId:String):QueryDecode<OptionalInt> {
		return switch singleStr(q, name, reqId) {
			case QueryBad(p): QueryBad(p);
			case QueryOk(""): QueryOk(IntAbsent);
			case QueryOk(raw):
				final parsed = Std.parseInt(raw);
				if (parsed == null || Std.string(parsed) != raw)
					return QueryBad(problemInvalidArgument(name, "invalid_value", '${Json.stringify(raw)} is not an integer', reqId));
				QueryOk(IntPresent(parsed));
		};
	}

	static function optLimit(q:Map<String, Array<String>>, reqId:String):QueryDecode<OptionalInt> {
		return switch optInt(q, "limit", reqId) {
			case QueryBad(p): QueryBad(p);
			case QueryOk(IntAbsent): QueryOk(IntAbsent);
			case QueryOk(IntPresent(v)) if (v < 0):
				QueryBad(problemInvalidArgument("limit", "invalid_value", "limit must be zero or greater; 0 means unlimited", reqId));
			case QueryOk(IntPresent(v)): QueryOk(IntPresent(v));
		};
	}

	static function parseMetaFields(q:Map<String, Array<String>>, name:String, reqId:String):QueryDecode<Array<IssueListMetadataFilter>> {
		final out = new Array<IssueListMetadataFilter>();
		for (entry in multiStr(q, name)) {
			final eq = entry.indexOf("=");
			if (eq <= 0)
				return QueryBad(problemInvalidArgument(name, "invalid_value", "metadata_field must be key=value", reqId));
			out.push({key: entry.substr(0, eq), value: entry.substr(eq + 1)});
		}
		return QueryOk(out);
	}

	/** Encodes one `IssueListItem` to JSON matching `types.IssueWithCounts`. */
	static function encodeIssueListItemJson(item:IssueListItem):String {
		final fields = encodeIssueRecordFields(item);
		if (item.labels != null && item.labels.length > 0)
			fields.push('"labels":[${[for (l in item.labels) Json.stringify(l)].join(",")}]');
		if (item.dependencies != null && item.dependencies.length > 0) {
			final deps = [
				for (d in item.dependencies) {
					final df = [
						'"issue_id":${Json.stringify(d.issueId)}',
						'"depends_on_id":${Json.stringify(d.dependsOnId)}',
						'"type":${Json.stringify(d.dependencyType)}'
					];
					if (d.createdAt != "") df.push('"created_at":${Json.stringify(d.createdAt)}');
					if (d.createdBy != "") df.push('"created_by":${Json.stringify(d.createdBy)}');
					'{${df.join(",")}}';
				}
			];
			fields.push('"dependencies":[${deps.join(",")}]');
		}
		fields.push('"dependency_count":${item.dependencyCount}');
		fields.push('"dependent_count":${item.dependentCount}');
		fields.push('"comment_count":${item.commentCount}');
		if (item.parent != "")
			fields.push('"parent":${Json.stringify(item.parent)}');
		return '{${fields.join(",")}}';
	}

	/** Encodes one `IssueDetails` to JSON matching `types.IssueDetails`. */
	static function encodeIssueDetailsJson(details:IssueDetails):String {
		final fields = encodeIssueRecordFields(details);
		if (details.labels != null && details.labels.length > 0)
			fields.push('"labels":[${[for (l in details.labels) Json.stringify(l)].join(",")}]');
		if (details.dependencies != null && details.dependencies.length > 0)
			fields.push('"dependencies":[${[for (d in details.dependencies) encodeIssueDependencyJson(d)].join(",")}]');
		if (details.dependents != null && details.dependents.length > 0)
			fields.push('"dependents":[${[for (d in details.dependents) encodeIssueDependencyJson(d)].join(",")}]');
		if (details.comments != null && details.comments.length > 0) {
			final comments = [
				for (c in details.comments)
					'{"id":${Json.stringify(c.id)},"issue_id":${Json.stringify(c.issueId)},"author":${Json.stringify(c.author)},"text":${Json.stringify(c.text)},"created_at":${Json.stringify(c.createdAt)}}'
			];
			fields.push('"comments":[${comments.join(",")}]');
		}
		if (details.parent != "")
			fields.push('"parent":${Json.stringify(details.parent)}');
		fields.push('"dependency_count":${details.dependencyCount}');
		fields.push('"dependent_count":${details.dependentCount}');
		if (details.commentCount.wireValue() != "0")
			fields.push('"comment_count":${details.commentCount.wireValue()}');
		switch details.epicProgress {
			case NoEpicProgress:
			case HasEpicProgress(total, closed, closeable):
				fields.push('"epic_progress":{"total_children":$total,"closed_children":$closed,"closeable":${closeable ? "true" : "false"}}');
		}
		return '{${fields.join(",")}}';
	}

	static function encodeIssueDependencyJson(dep:IssueDependency):String {
		final fields = encodeIssueRecordFields(dep);
		if (dep.labels != null && dep.labels.length > 0)
			fields.push('"labels":[${[for (l in dep.labels) Json.stringify(l)].join(",")}]');
		fields.push('"dependency_type":${Json.stringify(dep.dependencyType)}');
		return '{${fields.join(",")}}';
	}

	static function encodeIssueRecordFields(rec:beadshx.store.IssueRecord):Array<String> {
		final fields = ['"id":${Json.stringify(rec.id)}', '"title":${Json.stringify(rec.title)}'];
		if (rec.description != "")
			fields.push('"description":${Json.stringify(rec.description)}');
		if (rec.design != "")
			fields.push('"design":${Json.stringify(rec.design)}');
		if (rec.acceptanceCriteria != "")
			fields.push('"acceptance_criteria":${Json.stringify(rec.acceptanceCriteria)}');
		if (rec.notes != "")
			fields.push('"notes":${Json.stringify(rec.notes)}');
		if (rec.specId != "")
			fields.push('"spec_id":${Json.stringify(rec.specId)}');
		fields.push('"status":${Json.stringify(rec.status)}');
		fields.push('"priority":${rec.priority.wireValue()}');
		fields.push('"issue_type":${Json.stringify(rec.issueType)}');
		if (rec.assignee != "")
			fields.push('"assignee":${Json.stringify(rec.assignee)}');
		if (rec.owner != "")
			fields.push('"owner":${Json.stringify(rec.owner)}');
		switch rec.estimatedMinutes {
			case IntegerAbsent:
			case IntegerPresent(v):
				fields.push('"estimated_minutes":${v.wireValue()}');
		}
		if (rec.createdAt != "")
			fields.push('"created_at":${Json.stringify(rec.createdAt)}');
		if (rec.createdBy != "")
			fields.push('"created_by":${Json.stringify(rec.createdBy)}');
		if (rec.updatedAt != "")
			fields.push('"updated_at":${Json.stringify(rec.updatedAt)}');
		if (rec.startedAt != "")
			fields.push('"started_at":${Json.stringify(rec.startedAt)}');
		if (rec.closedAt != "")
			fields.push('"closed_at":${Json.stringify(rec.closedAt)}');
		if (rec.closeReason != "")
			fields.push('"close_reason":${Json.stringify(rec.closeReason)}');
		if (rec.closedBySession != "")
			fields.push('"closed_by_session":${Json.stringify(rec.closedBySession)}');
		if (rec.dueAt != "")
			fields.push('"due_at":${Json.stringify(rec.dueAt)}');
		if (rec.deferUntil != "")
			fields.push('"defer_until":${Json.stringify(rec.deferUntil)}');
		if (rec.externalRef != null)
			fields.push('"external_ref":${Json.stringify(rec.externalRef)}');
		if (rec.sourceSystem != "")
			fields.push('"source_system":${Json.stringify(rec.sourceSystem)}');
		if (!rec.metadata.isAbsent()) {
			switch rec.metadata.toJsonValue("metadata") {
				case Success(valid):
					fields.push('"metadata":${valid.wireValue()}');
				case Failure(_):
			}
		}
		if (rec.wispType != "")
			fields.push('"wisp_type":${Json.stringify(rec.wispType)}');
		if (rec.moleculeType != "")
			fields.push('"molecule_type":${Json.stringify(rec.moleculeType)}');
		return fields;
	}
}

/** Package-local `net/http.Server` extern exposing `WriteTimeout` without modifying `http/Server.hx`. */
@:go.import("net/http")
@:go.package("http")
@:go.name("Server")
@:go.struct
@:goNative
private extern class ServeHttpServerNative {
	public function new();

	@:go.name("Addr") public var addr:String;
	@:go.name("Handler") public var handler:Null<Handler>;
	@:go.name("ReadHeaderTimeout") @:go.valueField public var readHeaderTimeout:Duration;
	@:go.name("ReadTimeout") @:go.valueField public var readTimeout:Duration;
	@:go.name("WriteTimeout") @:go.valueField public var writeTimeout:Duration;
	@:go.name("IdleTimeout") @:go.valueField public var idleTimeout:Duration;
	@:go.name("MaxHeaderBytes") public var maxHeaderBytes:Int;

	@:go.name("Serve") public function serve(listener:Listener):Null<go.NativeError>;
	@:go.name("Shutdown") public function shutdown(ctx:Context):Null<go.NativeError>;
	@:go.name("Close") public function close():Null<go.NativeError>;
}

/** Package-local `syscall.SIGHUP` extern so `bd serve` shuts down cleanly on terminal hangup without modifying `SyscallPkg.hx`. */
@:go.import("syscall")
@:go.package("syscall")
@:goNative
private extern class ServeSignalPkg {
	@:go.name("SIGHUP") public static var sighup(default, never):Signal;
}
