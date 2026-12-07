import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fs.FsPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.time.TimePkg;
import beadshx.store.ServerCircuitBreaker;
import beadshx.store.ServerOpen;
import beadshx.store.ServerOpenRules;
import beadshx.store.ServerProbe;
import sys.FileSystem;

/**
	Native Go contract tests for Haxe-owned Dolt server open checks, fail-fast
	dial hints, socket fallback, gateway credential rejection and the file
	circuit breaker under `$TMPDIR/beads-circuit`.
**/
@:goNative
class Main {
	static function expectEqual(name:String, actual:String, expected:String):Void {
		if (actual != expected)
			throw '$name: expected "$expected", received "$actual"';
	}

	static function expectBool(name:String, actual:Bool, expected:Bool):Void {
		if (actual != expected)
			throw '$name: expected $expected, received $actual';
	}

	static function expectContains(name:String, actual:String, needle:String):Void {
		if (actual.indexOf(needle) < 0)
			throw '$name: expected "$actual" to contain "$needle"';
	}

	static function writeFile(path:String, content:String):Void {
		final err = OsPkg.writeFile(path, BytesPkg.newBufferString(content).bytes(), FsPkg.fileMode(384));
		if (err != null)
			throw 'write $path: ${err.text()}';
	}

	static function removeTree(path:String):Void {
		if (!FileSystem.exists(path))
			return;
		if (FileSystem.isDirectory(path)) {
			for (entry in FileSystem.readDirectory(path))
				removeTree(FilepathPkg.join(path, entry));
			FileSystem.deleteDirectory(path);
		} else {
			FileSystem.deleteFile(path);
		}
	}

	static function withCleanServerEnv(body:() -> Void):Void {
		final keys = [
			"BEADS_TEST_CIRCUIT_DIR",
			"BEADS_TEST_MODE",
			"BEADS_TEST_SERVER",
			"BEADS_DOLT_SERVER_HOST",
			"BEADS_DOLT_SERVER_PORT",
			"BEADS_DOLT_PORT",
			"BEADS_DOLT_SERVER_SOCKET",
			"BEADS_DOLT_SERVER_DATABASE",
			"BEADS_DOLT_SERVER_MODE",
			"BEADS_DOLT_SHARED_SERVER",
			"BEADS_DOLT_AUTO_START",
			"BEADS_DOLT_CREDENTIAL_COMMAND",
			"BEADS_CENTRAL_CONFIG",
			"BEADS_CREDENTIALS_FILE",
			"BEADS_PRODUCTION_PORT"
		];
		final saved = new Map<String, Null<String>>();
		for (key in keys) {
			saved.set(key, Sys.getEnv(key));
			Sys.putEnv(key, "");
		}
		try {
			body();
		} catch (error:haxe.Exception) {
			for (key in keys)
				Sys.putEnv(key, saved.get(key) == null ? "" : saved.get(key));
			throw error;
		}
		for (key in keys)
			Sys.putEnv(key, saved.get(key) == null ? "" : saved.get(key));
	}

	static function testCircuitBreaker(root:String):Void {
		final circuitDir = FilepathPkg.join(root, "circuit");
		Sys.putEnv("BEADS_TEST_CIRCUIT_DIR", circuitDir);
		Sys.putEnv("BEADS_TEST_MODE", "");

		expectBool("port 0 yields null breaker", ServerCircuitBreaker.maybeNew("127.0.0.1", 0, "beads") == null, true);

		var probeOk = false;
		final cb = ServerCircuitBreaker.maybeNew("127.0.0.1", 49123, "proj", () -> probeOk);
		expectBool("positive port yields breaker", cb != null, true);
		expectEqual("initial closed", cb.state(), ServerOpenRules.CIRCUIT_CLOSED);

		for (_ in 0...4) {
			cb.recordFailure();
			expectEqual("below threshold stays closed", cb.state(), ServerOpenRules.CIRCUIT_CLOSED);
			expectBool("below threshold allows", cb.allow(), true);
		}
		cb.recordFailure();
		expectEqual("5th failure trips open", cb.state(), ServerOpenRules.CIRCUIT_OPEN);
		expectBool("open inside cooldown rejects", cb.allow(), false);

		Sys.putEnv("BEADS_TEST_MODE", "1");
		expectBool("BEADS_TEST_MODE bypasses open breaker", cb.allow(), true);
		Sys.putEnv("BEADS_TEST_MODE", "");

		// Past cooldown with active probe succeeding resets to closed.
		final tenSecAgo = TimePkg.now().add(TimePkg.parseDuration("-10s").value1).format("2006-01-02T15:04:05.999999999Z07:00");
		writeFile(cb.filePath, ServerOpenRules.encodeCircuitState({
			state: ServerOpenRules.CIRCUIT_OPEN,
			failures: 5,
			firstFailure: tenSecAgo,
			lastFailure: tenSecAgo,
			trippedAt: tenSecAgo
		}));
		probeOk = true;
		expectBool("active probe recovery allows", cb.allow(), true);
		expectEqual("active probe resets to closed", cb.state(), ServerOpenRules.CIRCUIT_CLOSED);

		// Stale open breaker (>5m) auto-resets to closed on read.
		final tenMinAgo = TimePkg.now().add(TimePkg.parseDuration("-10m").value1).format("2006-01-02T15:04:05.999999999Z07:00");
		writeFile(cb.filePath, ServerOpenRules.encodeCircuitState({
			state: ServerOpenRules.CIRCUIT_OPEN,
			failures: 5,
			firstFailure: tenMinAgo,
			lastFailure: tenMinAgo,
			trippedAt: tenMinAgo
		}));
		expectEqual("stale open auto-resets", cb.state(), ServerOpenRules.CIRCUIT_CLOSED);

		// Cleanup removes legacy port-0, corrupt JSON, and stale open files while keeping fresh closed.
		final legacyFile = FilepathPkg.join(circuitDir, "beads-dolt-circuit-0.json");
		final corruptFile = FilepathPkg.join(circuitDir, "beads-dolt-circuit-corrupt.json");
		final staleFile = FilepathPkg.join(circuitDir, "beads-dolt-circuit-stale-1.json");
		final freshClosedFile = FilepathPkg.join(circuitDir, "beads-dolt-circuit-fresh-1.json");
		writeFile(legacyFile, "{}");
		writeFile(corruptFile, "{not-json");
		writeFile(staleFile, ServerOpenRules.encodeCircuitState({
			state: ServerOpenRules.CIRCUIT_OPEN,
			failures: 5,
			firstFailure: tenMinAgo,
			lastFailure: tenMinAgo,
			trippedAt: tenMinAgo
		}));
		writeFile(freshClosedFile, ServerOpenRules.encodeCircuitState({
			state: ServerOpenRules.CIRCUIT_CLOSED,
			failures: 0,
			firstFailure: "",
			lastFailure: "",
			trippedAt: ""
		}));
		ServerCircuitBreaker.cleanStaleFilesIn(circuitDir, false);
		expectBool("legacy port-0 removed", FileSystem.exists(legacyFile), false);
		expectBool("corrupt file removed", FileSystem.exists(corruptFile), false);
		expectBool("stale open file removed", FileSystem.exists(staleFile), false);
		expectBool("fresh closed file preserved", FileSystem.exists(freshClosedFile), true);
	}

	static function testServerOpenChecks(root:String):Void {
		final timeout = TimePkg.parseDuration("100ms").value1;
		final missingSocket = FilepathPkg.join(root, "missing.sock");
		expectEqual("unreachable socket+tcp keeps socket", ServerProbe.resolveSocketTransport(missingSocket, "127.0.0.1", 1, timeout), missingSocket);

		// 1. Test-database firewall refuses test-prefixed DB without BEADS_TEST_SERVER=1.
		final testDbDir = FilepathPkg.join(root, "testdb-ws");
		FileSystem.createDirectory(testDbDir);
		writeFile(FilepathPkg.join(testDbDir, "metadata.json"), '{"backend":"dolt","dolt_mode":"server","dolt_database":"beads_test_source"}');
		Sys.putEnv("BEADS_DOLT_PORT", "1");
		switch ServerOpen.preflightReadOnly(testDbDir) {
			case ServerOpenFailed(msg):
				expectContains("test-db firewall error", msg, 'refusing to connect test database "beads_test_source" to server 127.0.0.1:1');
			case ServerOpenReachable(_):
				throw "test-db firewall should have refused";
		}

		// 2. Host-inferred remote server (no dolt_mode) discards local dolt-server.port and defaults to 3307.
		Sys.putEnv("BEADS_DOLT_PORT", "");
		final remoteDir = FilepathPkg.join(root, "remote-ws");
		FileSystem.createDirectory(remoteDir);
		writeFile(FilepathPkg.join(remoteDir, "metadata.json"), '{"backend":"dolt","dolt_database":"beads","dolt_server_host":"198.51.100.1"}');
		writeFile(FilepathPkg.join(remoteDir, "dolt-server.port"), "44444\n");
		switch ServerOpen.preflightReadOnly(remoteDir) {
			case ServerOpenFailed(msg):
				expectContains("remote discards port file and dials 3307", msg, "Dolt server unreachable at 198.51.100.1:3307:");
				expectContains("remote uses external hint", msg, "nc -zv 198.51.100.1 3307");
			case ServerOpenReachable(_):
				throw "remote unreachable workspace should have failed";
		}

		// 3. Socket unreachable hint.
		final sockDir = FilepathPkg.join(root, "sock-ws");
		FileSystem.createDirectory(sockDir);
		writeFile(FilepathPkg.join(sockDir, "metadata.json"),
			'{"backend":"dolt","dolt_mode":"server","dolt_database":"beads","dolt_server_socket":"${missingSocket}"}');
		Sys.putEnv("BEADS_DOLT_PORT", "1");
		switch ServerOpen.preflightReadOnly(sockDir) {
			case ServerOpenFailed(msg):
				expectContains("socket unreachable address", msg, 'Dolt server unreachable at ${missingSocket}:');
				expectContains("socket unreachable hint", msg, "Auto-start is not supported in socket mode.");
			case ServerOpenReachable(_):
				throw "missing socket workspace should have failed";
		}

		// 4. Gateway credential command fail-closed and invalid-character rejection.
		final gwDir = FilepathPkg.join(root, "gw-ws");
		FileSystem.createDirectory(gwDir);
		writeFile(FilepathPkg.join(gwDir, "metadata.json"), '{"backend":"dolt","dolt_mode":"server","dolt_database":"beads"}');
		Sys.putEnv("BEADS_DOLT_CREDENTIAL_COMMAND", "exit 1");
		switch ServerOpen.preflightReadOnly(gwDir) {
			case ServerOpenFailed(msg):
				expectContains("failing gateway command fails closed", msg, "resolving dolt credential command: credential command failed:");
			case ServerOpenReachable(_):
				throw "failing gateway command should have failed";
		}
		Sys.putEnv("BEADS_DOLT_CREDENTIAL_COMMAND", "printf bad:user");
		switch ServerOpen.preflightReadOnly(gwDir) {
			case ServerOpenFailed(msg):
				expectContains("bad char gateway token rejected", msg, "cannot be placed in the connection username");
			case ServerOpenReachable(_):
				throw "invalid gateway token should have failed";
		}
		Sys.putEnv("BEADS_DOLT_CREDENTIAL_COMMAND", "");

		// 5. Auto-start disabled hint vs default hint.
		Sys.putEnv("BEADS_DOLT_AUTO_START", "0");
		switch ServerOpen.preflightReadOnly(gwDir) {
			case ServerOpenFailed(msg):
				expectContains("auto-start disabled hint", msg, "Dolt server auto-start is disabled (dolt.auto-start: false).");
			case ServerOpenReachable(_):
				throw "port 1 should be unreachable";
		}
		Sys.putEnv("BEADS_DOLT_AUTO_START", "");
		switch ServerOpen.preflightReadOnly(gwDir) {
			case ServerOpenFailed(msg):
				expectContains("default hint", msg, "The Dolt server may not be running. Try:");
			case ServerOpenReachable(_):
				throw "port 1 should be unreachable";
		}
	}

	static function main():Void {
		final root = FilepathPkg.join(OsPkg.tempDir(), 'beadshx-server-open-native-${TimePkg.now().unix()}');
		removeTree(root);
		FileSystem.createDirectory(root);
		try {
			withCleanServerEnv(() -> {
				testCircuitBreaker(root);
				testServerOpenChecks(root);
			});
		} catch (error:haxe.Exception) {
			removeTree(root);
			Sys.stderr().writeString('server open native failed: ${error.message}\n');
			Sys.exit(1);
		}
		removeTree(root);
		Sys.println("server open native: PASS");
	}
}
