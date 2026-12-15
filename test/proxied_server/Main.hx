import beadshx.store.ProxiedServerRules.ExternalDoltConfig;
import beadshx.store.ProxiedServerRules.PidFileValidation;
import beadshx.store.ProxiedServerRules.ProxiedMetadataState;
import beadshx.store.ProxiedServerRules.ProxyIdentReply;
import beadshx.store.ProxiedServerRules.ProxyPidFile;
import beadshx.store.ProxiedServerRules.bytesToLowerHex;
import beadshx.store.ProxiedServerRules.checkUpstreamMatch;
import beadshx.store.ProxiedServerRules.decodeProxiedClientInfo;
import beadshx.store.ProxiedServerRules.decodeProxyPidFile;
import beadshx.store.ProxiedServerRules.externalDoltServerId;
import beadshx.store.ProxiedServerRules.formatUint64Halves;
import beadshx.store.ProxiedServerRules.formatWindowsBirthToken;
import beadshx.store.ProxiedServerRules.hmacSha256;
import beadshx.store.ProxiedServerRules.identReplyMatchesPidFile;
import beadshx.store.ProxiedServerRules.parseLinuxProcStatStartTime;
import beadshx.store.ProxiedServerRules.resolveProxiedTopologyForInspection;
import beadshx.store.ProxiedServerRules.resolvedExternalUser;
import beadshx.store.ProxiedServerRules.sha256HexString;
import beadshx.store.ProxiedServerRules.signIdentReplyMac;
import beadshx.store.ProxiedServerRules.teamServerIdentityError;
import beadshx.store.ProxiedServerRules.teamServerSchemaError;
import beadshx.store.ProxiedServerRules.validateExternalDoltConfig;
import beadshx.store.ProxiedServerRules.validateProxyPidFileV2;
import beadshx.store.ProxiedServerRules.validateProxySecret;
import beadshx.store.ProxiedServerRules.validateSqlIdentifier;
import beadshx.store.ProxiedServerRules.verifyIdentReply;
import haxe.io.Bytes;

/** Focused interpreter tests for Haxe-owned proxied-server rules and wire codecs (`beadshx-93q9.6.12`). */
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

	static function isAbs(path:String):Bool {
		return StringTools.startsWith(path, "/");
	}

	static function joinHostPort(host:String, port:String):String {
		return host.indexOf(":") >= 0 ? '[$host]:$port' : '$host:$port';
	}

	static function main():Void {
		// Topology resolution: absent metadata & non-proxied mode fail closed.
		switch resolveProxiedTopologyForInspection("", ProxiedMetadataAbsent, null, "", "", "") {
			case Failure(msg):
				expectContains("empty beadsDir", msg, "beadsDir must be set");
			case Success(_):
				throw "empty beadsDir should fail";
		}
		switch resolveProxiedTopologyForInspection("/tmp/.beads", ProxiedMetadataAbsent, null, "", "", "") {
			case Failure(msg):
				expectContains("absent metadata", msg, "proxied-server workspace");
			case Success(_):
				throw "absent metadata should fail";
		}
		switch resolveProxiedTopologyForInspection("/tmp/.beads", ProxiedMetadataPresent(["dolt_mode" => "server"]), null, "", "", "") {
			case Failure(msg):
				expectContains("server mode rejected", msg, "proxied-server workspace");
			case Success(_):
				throw "server mode should fail";
		}

		// Topology resolution: database override precedence & preserved expectedProjectId (beadshx-bu7v).
		final meta = [
			"backend" => "dolt",
			"dolt_mode" => "PROXIED-SERVER",
			"dolt_database" => "meta_db",
			"dolt_team_server" => "true",
			"project_id" => "proj-uuid-123"
		];
		switch resolveProxiedTopologyForInspection("/tmp/.beads", ProxiedMetadataPresent(meta), null, "", "env_db", "") {
			case Failure(msg):
				throw 'env db failed: $msg';
			case Success(topo):
				expectEqual("env db overrides metadata", topo.database, "env_db");
				expectBool("team server flag", topo.teamServer, true);
				expectEqual("expectedProjectId preserved", topo.expectedProjectId, "proj-uuid-123");
		}
		switch resolveProxiedTopologyForInspection("/tmp/.beads", ProxiedMetadataPresent(meta), null, "override_db", "env_db", "") {
			case Failure(msg):
				throw 'override db failed: $msg';
			case Success(topo):
				expectEqual("override wins over env", topo.database, "override_db");
				expectEqual("expectedProjectId preserved on override", topo.expectedProjectId, "proj-uuid-123");
		}
		final teamNoId = ["dolt_mode" => "proxied-server", "dolt_team_server" => "true"];
		switch resolveProxiedTopologyForInspection("/tmp/.beads", ProxiedMetadataPresent(teamNoId), null, "", "", "") {
			case Failure(msg):
				expectContains("team-server missing project_id", msg, "bd init --team-server");
			case Success(_):
				throw "team-server without project_id should fail";
		}

		// Sidecar JSON decoding + external Dolt validation + external server ID.
		final sidecarRaw = '{"root_path":"/var/proxy","port":3308,"external":{"host":"127.0.0.1","port":3307,"user":"dolt","tls_required":false}}';
		final sidecar = switch decodeProxiedClientInfo(sidecarRaw) {
			case Failure(msg): throw 'decode sidecar failed: $msg';
			case Success(value): value;
		};
		expectEqual("sidecar root_path", sidecar.rootPath, "/var/proxy");
		expectEqual("sidecar port", Std.string(sidecar.port), "3308");
		expectBool("sidecar external present", sidecar.external != null, true);
		expectEqual("external resolved user", resolvedExternalUser(sidecar.external), "dolt");
		expectBool("valid external config", validateExternalDoltConfig(sidecar.external, isAbs, quote) == null, true);
		expectEqual("external server id", externalDoltServerId(sidecar.external, joinHostPort), sha256HexString("tcp://127.0.0.1:3307"));
		switch resolveProxiedTopologyForInspection("/tmp/.beads", ProxiedMetadataPresent(["dolt_mode" => "proxied-server"]), sidecar, "", "", "s3cr3t") {
			case Failure(msg):
				throw 'external topology failed: $msg';
			case Success(topo):
				expectEqual("default db", topo.database, "beads");
				expectEqual("external password wired", topo.rootPassword, "s3cr3t");
				expectEqual("sidecar root wired", topo.sidecarRootPath, "/var/proxy");
		}

		final badExt:ExternalDoltConfig = {
			host: "db.internal",
			port: 0,
			socket: "",
			user: "",
			tlsRequired: false,
			tlsCaCert: "",
			tlsCert: "",
			tlsKey: "",
			tlsServerName: "",
			tlsSkipVerify: false,
			keepAliveNanos: ""
		};
		expectContains("host without port rejected", validateExternalDoltConfig(badExt, isAbs, quote), "Host requires Port");

		// Proxy pidfile decoding and ValidateV2.
		final pidRaw = '{"pid":4242,"port":3308,"upstream_id":"abc","schema":2,"kind":"db-proxy","birth":"darwin-v1:100.200","root_id":"deadbeef","control_port":3309}';
		final pf = switch decodeProxyPidFile(pidRaw) {
			case Failure(msg): throw 'decode pidfile failed: $msg';
			case Success(value): value;
		};
		expectBool("pidfile v2 valid", validateProxyPidFileV2(pf) == PidFileValid, true);
		final legacyPf:ProxyPidFile = {
			pid: 42,
			port: 3308,
			upstreamId: "",
			schema: 1,
			kind: "db-proxy",
			birth: "b",
			rootId: "r",
			controlPort: 3309
		};
		expectBool("legacy schema detected", validateProxyPidFileV2(legacyPf).match(PidFileLegacy(_)), true);

		// Secret validation, RFC 2104 HMAC-SHA256, and IDENT reply verification.
		final testKeyHex = [for (_ in 0...4) "0123456789abcdef"].join("");
		switch validateProxySecret('  $testKeyHex\n') {
			case Failure(msg):
				throw 'valid secret failed: $msg';
			case Success(s):
				expectEqual("trimmed secret", s, testKeyHex);
		}
		expectBool("short secret rejected", validateProxySecret("abcd").match(Failure(_)), true);

		// RFC 4231 Test Case 2: HMAC-SHA256("Jefe", "what do ya want for nothing?")
		final rfcMac = bytesToLowerHex(hmacSha256(Bytes.ofString("Jefe"), Bytes.ofString("what do ya want for nothing?")));
		expectEqual("RFC 4231 HMAC-SHA256 vector", rfcMac, "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843");

		final nonce = [for (_ in 0...2) "0011223344556677"].join("");
		final unsignedReply:ProxyIdentReply = {
			schema: 2,
			role: "db-proxy",
			rootId: "deadbeef",
			upstreamId: "abc",
			pid: 4242,
			birth: "darwin-v1:100.200",
			dataPort: 3308,
			controlPort: 3309,
			mac: ""
		};
		final mac = switch signIdentReplyMac(unsignedReply, testKeyHex, nonce) {
			case Failure(msg): throw 'sign ident failed: $msg';
			case Success(v): v;
		};
		final signedReply:ProxyIdentReply = {
			schema: unsignedReply.schema,
			role: unsignedReply.role,
			rootId: unsignedReply.rootId,
			upstreamId: unsignedReply.upstreamId,
			pid: unsignedReply.pid,
			birth: unsignedReply.birth,
			dataPort: unsignedReply.dataPort,
			controlPort: unsignedReply.controlPort,
			mac: mac
		};
		expectBool("valid ident reply verified", verifyIdentReply(signedReply, testKeyHex, nonce) == null, true);
		expectBool("wrong nonce fails verification", verifyIdentReply(signedReply, testKeyHex, [for (_ in 0...2) "ffeeddccbbaa9988"].join("")) != null, true);
		expectBool("ident matches pidfile", identReplyMatchesPidFile(signedReply, pf, "deadbeef"), true);
		expectBool("ident rejects wrong rootId", identReplyMatchesPidFile(signedReply, pf, "other"), false);
		expectBool("upstream match ok", checkUpstreamMatch("/r", "abc", "abc") == null, true);
		expectContains("upstream mismatch", checkUpstreamMatch("/r", "want", "got"), "fronts upstream got, not want");

		// SQL identifier validation, Linux /proc/<pid>/stat parsing, and team-server diagnostics.
		expectBool("valid sql id", validateSqlIdentifier("beads_proj_1", quote) == null, true);
		expectContains("hyphen sql id rejected", validateSqlIdentifier("bad-name", quote), "invalid identifier");
		final statLine = "1234 (my (weird) proc) S 1 1234 1234 0 -1 4194304 10 0 0 0 1 2 0 0 20 0 1 0 987654321 1000 50";
		switch parseLinuxProcStatStartTime(statLine) {
			case LinuxProcStartTime(v):
				expectEqual("linux stat starttime", v, "987654321");
			case other:
				throw 'expected starttime, got $other';
		}
		final zombieLine = "1234 (defunct) Z 1 1234 1234 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 987654321 0 0";
		expectBool("linux zombie gone", parseLinuxProcStatStartTime(zombieLine) == LinuxProcGone, true);

		expectContains("team schema missing", teamServerSchemaError("db", 0, 65, quote), "bts init");
		expectContains("team schema behind", teamServerSchemaError("db", 64, 65, quote), "bts migrate");
		expectBool("team schema current ok", teamServerSchemaError("db", 65, 65, quote) == null, true);
		expectContains("team identity mismatch", teamServerIdentityError("db", "id-a", "id-b", quote), "PROJECT IDENTITY MISMATCH");

		// Windows FILETIME unsigned 64-bit birth tokens across bit-31 sign boundary.
		expectEqual("windows filetime zero", formatWindowsBirthToken(0, 0), "windows-v1:0");
		expectEqual("windows filetime max signed low", formatWindowsBirthToken(0, 0x7FFFFFFF), "windows-v1:2147483647");
		expectEqual("windows filetime bit31 low", formatWindowsBirthToken(0, 0x80000000), "windows-v1:2147483648");
		expectEqual("windows filetime max low", formatWindowsBirthToken(0, 0xFFFFFFFF), "windows-v1:4294967295");
		expectEqual("windows filetime high=1 low=0", formatWindowsBirthToken(1, 0), "windows-v1:4294967296");
		expectEqual("windows filetime high=1 bit31 low", formatWindowsBirthToken(1, 0x80000000), "windows-v1:6442450944");
		expectEqual("windows filetime realistic bit31 low", formatWindowsBirthToken(0x01DB4F2A, 0x80000000), "windows-v1:133787657892265984");
		expectEqual("windows filetime realistic high low", formatWindowsBirthToken(0x01DB4F2A, 0xFEDCBA98), "windows-v1:133787660020660888");
		expectEqual("windows filetime max int64", formatWindowsBirthToken(0x7FFFFFFF, 0xFFFFFFFF), "windows-v1:9223372036854775807");
		expectEqual("windows filetime bit63 set", formatWindowsBirthToken(0x80000000, 0), "windows-v1:9223372036854775808");
		expectEqual("windows filetime max uint64", formatUint64Halves(0xFFFFFFFF, 0xFFFFFFFF), "18446744073709551615");

		Sys.println("proxied server rules: PASS");
	}
}
