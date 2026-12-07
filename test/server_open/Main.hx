import beadshx.store.ServerOpenRules;
import beadshx.store.ServerOpenRules.CIRCUIT_CLOSED;
import beadshx.store.ServerOpenRules.CIRCUIT_OPEN;
import beadshx.store.ServerOpenRules.ServerPortSource;

/** Focused interpreter tests for Haxe-owned Dolt server open rules. */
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

	static function quote(value:String):String {
		return '"$value"';
	}

	static function main():Void {
		// Port source labels and authority.
		expectEqual("port source env", ServerOpenRules.portSourceName(PortSourceEnv), "env");
		expectEqual("port source port_file", ServerOpenRules.portSourceName(PortSourcePortFile), "port_file");
		expectEqual("port source external_host_default", ServerOpenRules.portSourceName(PortSourceExternalHostDefault), "external_host_default");
		expectBool("env authoritative", ServerOpenRules.isAuthoritativePortSource(PortSourceEnv), true);
		expectBool("metadata authoritative", ServerOpenRules.isAuthoritativePortSource(PortSourceMetadataJSON), true);
		expectBool("port_file not authoritative", ServerOpenRules.isAuthoritativePortSource(PortSourcePortFile), false);
		expectBool("external default not authoritative", ServerOpenRules.isAuthoritativePortSource(PortSourceExternalHostDefault), false);

		// Backend validation.
		expectBool("empty backend allowed", ServerOpenRules.requireDoltBackendError("", quote) == null, true);
		expectBool("dolt backend allowed", ServerOpenRules.requireDoltBackendError("dolt", quote) == null, true);
		final sqliteErr = ServerOpenRules.requireDoltBackendError("sqlite", quote);
		expectBool("sqlite rejected", sqliteErr != null, true);
		expectContains("sqlite rationale", sqliteErr, "SQLite backend was rolled back");
		final pgErr = ServerOpenRules.requireDoltBackendError("postgres", quote);
		expectBool("postgres rejected", pgErr != null, true);
		expectContains("postgres rationale", pgErr, "general-purpose server databases");
		final unknownErr = ServerOpenRules.requireDoltBackendError("mongo", quote);
		expectBool("unknown rejected", unknownErr != null, true);
		expectContains("unknown guarantee", unknownErr, "no storage database was opened or modified");

		// Central config defaults fill zero values only.
		final project = [
			"dolt_mode" => "",
			"dolt_server_host" => "project.example.com",
			"dolt_server_port" => "0",
			"dolt_server_user" => "",
			"dolt_server_tls" => "false"
		];
		final central = [
			"dolt_mode" => "server",
			"dolt_server_host" => "central.example.com",
			"dolt_server_port" => "3309",
			"dolt_server_user" => "svc",
			"dolt_server_tls" => "true"
		];
		ServerOpenRules.applyCentralServerDefaults(project, central);
		expectEqual("central fills mode", project.get("dolt_mode"), "server");
		expectEqual("project host preserved", project.get("dolt_server_host"), "project.example.com");
		expectEqual("central fills port", project.get("dolt_server_port"), "3309");
		expectEqual("central fills user", project.get("dolt_server_user"), "svc");
		expectEqual("central enables tls", project.get("dolt_server_tls"), "true");

		// Host classification and precedence.
		expectBool("localhost local", ServerOpenRules.isExternalServerHost("  LocalHost "), false);
		expectBool("0.0.0.0 local", ServerOpenRules.isExternalServerHost("0.0.0.0"), false);
		expectBool("ipv6 loopback local", ServerOpenRules.isExternalServerHost("[::1]"), false);
		expectBool("remote host external", ServerOpenRules.isExternalServerHost("db.internal"), true);
		expectEqual("host env wins", ServerOpenRules.resolveServerHost("env.host", "meta.host", "yaml.host"), "env.host");
		expectEqual("host meta wins", ServerOpenRules.resolveServerHost("", "meta.host", "yaml.host"), "meta.host");
		expectEqual("host yaml wins", ServerOpenRules.resolveServerHost("", "", "yaml.host"), "yaml.host");
		expectEqual("host default", ServerOpenRules.resolveServerHost("", "", ""), "127.0.0.1");

		// FNV-64a test-mode database name hashing matches Go hash/fnv.New64a().
		expectEqual("fnv64a empty", ServerOpenRules.fnv64aHex(""), "cbf29ce484222325");
		expectEqual("fnv64a foobar", ServerOpenRules.fnv64aHex("foobar"), "85944171f73967e8");

		// Credentials INI parsing and permissions warning.
		final ini = "# comment\n[127.0.0.1:3307]\npassword = local-secret # inline\n[db.example.com:3307]\npassword=team-secret\n";
		expectEqual("ini local section", ServerOpenRules.parseCredentialsPassword(ini, "127.0.0.1:3307"), "local-secret");
		expectEqual("ini remote section", ServerOpenRules.parseCredentialsPassword(ini, "db.example.com:3307"), "team-secret");
		expectEqual("ini missing section", ServerOpenRules.parseCredentialsPassword(ini, "other:3307"), "");
		expectBool("0600 credentials ok", ServerOpenRules.credentialsPermissionWarning("/tmp/creds", "-rw-------") == null, true);
		final permWarn = ServerOpenRules.credentialsPermissionWarning("/tmp/creds", "-rw-r--r--");
		expectBool("0644 credentials warns", permWarn != null, true);
		expectContains("0644 octal", permWarn, "(0644)");

		// Gateway credential parsing and DSN safety.
		switch ServerOpenRules.parseCredentialOutput("  eyJhbGciOiJSUzI1NiJ9.payload.sig\n") {
			case CredentialParsed(token, _, _, _):
				expectEqual("bare jwt", token, "eyJhbGciOiJSUzI1NiJ9.payload.sig");
			case CredentialParseFailed(msg):
				throw 'bare jwt failed: $msg';
		}
		switch ServerOpenRules.parseCredentialOutput('{"access_token":"tok123","expires_in":120}') {
			case CredentialParsed(token, _, _, expiresIn):
				expectEqual("oauth token", token, "tok123");
				expectEqual("oauth expires_in", Std.string(expiresIn), "120");
			case CredentialParseFailed(msg):
				throw 'oauth json failed: $msg';
		}
		expectBool("whitespace bare rejected", ServerOpenRules.parseCredentialOutput("not a token").match(CredentialParseFailed(_)), true);
		expectBool("empty output rejected", ServerOpenRules.parseCredentialOutput("   ").match(CredentialParseFailed(_)), true);
		expectBool("colon token rejected", ServerOpenRules.gatewayIdentityError("bad:token", "BEADS_DOLT_CREDENTIAL_COMMAND") != null, true);
		expectBool("clean token accepted", ServerOpenRules.gatewayIdentityError("good.token_1", "BEADS_DOLT_CREDENTIAL_COMMAND") == null, true);

		// Production port detection and BEADS_TEST_SERVER opt-out.
		final prodDefault = ServerOpenRules.productionPortReasons(3307, "/tmp/b", true, "4444", 4444);
		expectEqual("3307 unconditional count", Std.string(prodDefault.length), "1");
		expectContains("3307 reason", prodDefault[0], "DefaultSQLPort");
		final prodHeuristics = ServerOpenRules.productionPortReasons(4444, "/tmp/b", false, "4444", 4444);
		expectEqual("both heuristics fire", Std.string(prodHeuristics.length), "2");
		final prodSuppressed = ServerOpenRules.productionPortReasons(4444, "/tmp/b", true, "4444", 4444);
		expectEqual("heuristics suppressed by BEADS_TEST_SERVER", Std.string(prodSuppressed.length), "0");

		// Unreachable server hint branches.
		expectContains("socket hint", ServerOpenRules.unreachableServerError("/tmp/d.sock", "no such file", "/tmp/d.sock", "127.0.0.1", 3307, false, true),
			"not listening on socket /tmp/d.sock");
		expectContains("external hint", ServerOpenRules.unreachableServerError("db.example:3307", "refused", "", "db.example", 3307, false, true),
			"nc -zv db.example 3307");
		expectContains("auto-start disabled hint", ServerOpenRules.unreachableServerError("127.0.0.1:1", "refused", "", "127.0.0.1", 1, false, true),
			"auto-start is disabled");
		expectContains("default hint", ServerOpenRules.unreachableServerError("127.0.0.1:1", "refused", "", "127.0.0.1", 1, false, false),
			"The Dolt server may not be running");

		// Circuit breaker filename, state JSON, and connection-error filter.
		expectEqual("breaker filename", ServerOpenRules.circuitBreakerFilename("127.0.0.1", 3307, "proj/a"), "beads-dolt-circuit-127-0-0-1-3307-proj-a.json");
		final encoded = ServerOpenRules.encodeCircuitState({
			state: CIRCUIT_OPEN,
			failures: 5,
			firstFailure: "2026-12-07T08:00:00Z",
			lastFailure: "2026-12-07T08:00:05Z",
			trippedAt: "2026-12-07T08:00:05Z"
		});
		final decoded = ServerOpenRules.decodeCircuitState(encoded);
		expectBool("breaker decode ok", decoded != null, true);
		expectEqual("breaker state", decoded.state, CIRCUIT_OPEN);
		expectEqual("breaker failures", Std.string(decoded.failures), "5");
		expectEqual("breaker trippedAt", decoded.trippedAt, "2026-12-07T08:00:05Z");
		expectBool("corrupt breaker json null", ServerOpenRules.decodeCircuitState("{bad") == null, true);
		expectBool("empty state defaults closed", ServerOpenRules.decodeCircuitState("{}").state == CIRCUIT_CLOSED, true);
		expectBool("connection refused triggers breaker", ServerOpenRules.isConnectionErrorMessage("dial tcp: connection refused", false), true);
		expectBool("mysql 1105 never triggers breaker", ServerOpenRules.isConnectionErrorMessage("Error 1105: connection refused", true), false);

		Sys.println("server open rules: PASS");
	}
}
