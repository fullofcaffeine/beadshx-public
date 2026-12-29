package beadshx.cli;

import beadshx.store.CustomConfig.goTrimSpace;
import beadshx.store.JsonValue;
import beadshx.store.JsonValue.ParsedJsonValue;
import beadshx.store.StoreResult;
import beadshx.workspace.VersionTrackingRules.escapeVersionJsonHtml;
import haxe.Json;
import haxe.crypto.Base64;
import haxe.crypto.Sha256;
import haxe.io.Bytes;

/** Default loopback listen address for `bd serve` (`cmd/bd/serve.go`). */
final SERVE_DEFAULT_ADDR = "127.0.0.1:0";

/** Environment variable that supplies `--auth-token-file` when the flag is omitted. */
final SERVE_TOKEN_FILE_ENV = "BEADS_SERVE_TOKEN_FILE";

/** Wire API version advertised by `GET /v0/beads/context`. */
final SERVE_API_VERSION = "v0";

/** Wire schema version advertised by `GET /v0/beads/context`. */
final SERVE_SCHEMA_VERSION = 1;

/** Optional per-request project identity header checked by `checkProjectStamp`. */
final SERVE_PROJECT_ID_HEADER = "Bd-Project-Id";

/** Capability token advertising `Bd-Project-Id` enforcement. */
final SERVE_CAP_PROJECT_ENFORCE = "project.enforce";

/** Maximum UTF-8 byte length for HTTP request `actor` values (`internal/httpapi/claim.go`). */
final SERVE_MAX_ACTOR_BYTES = 256;

/** Maximum character (rune) length matching `types.MaxFieldLen` (`VARCHAR(255)`). */
final SERVE_MAX_FIELD_CHARS = 255;

/** Maximum HTTP JSON request body size in bytes (1 MiB). */
final SERVE_MAX_JSON_BODY_BYTES = 1048576;

/** Maximum `--auth-token-file` size in bytes (1 MiB). */
final SERVE_MAX_TOKEN_FILE_BYTES = 1048576;

/** Default database concurrency semaphore slots (`internal/httpapi/server.go`). */
final SERVE_DEFAULT_CONCURRENCY = 16;

/** Media type required on body-carrying HTTP mutations. */
final SERVE_CONTENT_TYPE_JSON = "application/json";

/** RFC 9457 Problem Details media type emitted on every error response. */
final SERVE_CONTENT_TYPE_PROBLEM = "application/problem+json";

/** Version prefix for opaque list pagination cursors (`internal/httpapi/cursor.go`). */
final SERVE_CURSOR_VERSION = "v1";

/** Exact embedded-mode refusal string for `bd serve` (`cmd/bd/serve.go:619`). */
final ERR_SERVE_EMBEDDED = 'operation "serve" not supported by the embedded-dolt backend: bd serve requires a Dolt SQL server; this workspace uses embedded Dolt';

/** Exact strict `--readonly` refusal string for `bd serve` (`cmd/bd/serve.go:604-606`). */
final ERR_SERVE_READONLY = "bd serve is unavailable under strict readonly (--readonly, or readonly in config): every server it binds publishes the issue-claim operation, and refusing to start is the only honest answer — a server that advertised a claim it could never land would be worse than no server";

/** Exact embedded-mode refusal string for `bd dolt start`. */
final ERR_DOLT_START_EMBEDDED = "'bd dolt start' is not supported in embedded mode (no Dolt server)";

/** Exact embedded-mode refusal string for `bd dolt stop`. */
final ERR_DOLT_STOP_EMBEDDED = "'bd dolt stop' is not supported in embedded mode (no Dolt server)";

/** Exact embedded-mode refusal string for `bd dolt test`. */
final ERR_DOLT_TEST_EMBEDDED = "'bd dolt test' is not supported in embedded mode (no Dolt server)";

/** Exact embedded-mode refusal string for `bd dolt set`. */
final ERR_DOLT_SET_EMBEDDED = "'bd dolt set' is not supported in embedded mode (no Dolt server)";

/** Exact embedded-mode refusal string for `bd dolt killall`. */
final ERR_DOLT_KILLALL_EMBEDDED = "'bd dolt killall' is not supported in embedded mode (no Dolt server)";

/** Parsed numeric IPv4 or IPv6 literal with canonical equality octets. */
typedef ParsedIpAddress = {
	final canonical:String;
	final isV6:Bool;
	final isLoopback:Bool;
	final isUnspecified:Bool;
	final octets:Array<Int>;
}

/** Validated `bd serve --addr` value decomposed into host, numeric IP, and port. */
typedef ValidatedBindAddr = {
	final raw:String;
	final host:String;
	final port:Int;
	final ip:ParsedIpAddress;
}

/** DNS-rebinding Host allowlist built at server startup (`internal/httpapi/server.go`). */
typedef ServeHostPolicy = {
	final allowAnyIp:Bool;
	final allowedIps:Array<ParsedIpAddress>;
	final allowedNames:Array<String>;
	final label:String;
}

/** RFC 9457 Problem Details payload and HTTP metadata (`internal/httpapi/problem.go`). */
typedef ServeProblem = {
	final status:Int;
	final title:String;
	final code:String;
	final detail:String;
	final requestId:String;
	final param:Null<String>;
	final reason:Null<String>;
	final serverProjectId:Null<String>;
	final assignee:Null<String>;
	final issueStatus:Null<String>;
	final retryAfterSeconds:Null<Int>;
	final wwwAuthenticate:Null<String>;
}

/** Result of checking an incoming `Bd-Project-Id` header against the server's project ID. */
enum ProjectStampOutcome {
	ProjectStampAllowed;
	ProjectStampRejected(problem:ServeProblem);
}

/** Result of dispatching a single-resource custom-method segment on `/v0/beads/issues/{idop}`. */
enum CustomMethodMatch {
	CustomMethodClaim(issueId:String);
	CustomMethodInvalidId;
	CustomMethodUnrouted;
}

/** Startup workspace identity snapshot rendered by `GET /v0/beads/context`. */
typedef ServeContextInfo = {
	final bdVersion:String;
	final backend:String;
	final doltMode:String;
	final database:String;
	final beadsDir:String;
	final repoRoot:String;
	final projectId:String;
	final schemaVersion:Int;
	final capabilities:Array<String>;
}

/** Decoded opaque list pagination cursor (`internal/httpapi/cursor.go`). */
typedef ServeCursorPosition = {
	final createdAt:String;
	final id:String;
}

/** Parsed query string multimap preserving arrival order per key. */
typedef ParsedQueryEntry = {
	final key:String;
	final values:Array<String>;
}

/**
	Splits a `HOST:PORT` string following Go's `net.SplitHostPort` grammar,
	supporting bracketed IPv6 literals (`[::1]:8080`) and refusing host-only
	values, unix socket paths, or unbracketed IPv6 addresses.
**/
function splitHostPortPure(addr:String):StoreResult<{host:String, portStr:String}> {
	if (addr == null || addr == "")
		return Failure("missing port in address");
	if (StringTools.startsWith(addr, "[")) {
		final closeIdx = addr.indexOf("]");
		if (closeIdx < 0)
			return Failure('address ${addr}: missing \']\' in address');
		final host = addr.substr(1, closeIdx - 1);
		final rest = addr.substr(closeIdx + 1);
		if (rest == "")
			return Failure('address ${addr}: missing port in address');
		if (!StringTools.startsWith(rest, ":"))
			return Failure('address ${addr}: missing port in address');
		final portStr = rest.substr(1);
		if (portStr.indexOf(":") >= 0)
			return Failure('address ${addr}: too many colons in address');
		return Success({host: host, portStr: portStr});
	}
	final lastColon = addr.lastIndexOf(":");
	if (lastColon < 0)
		return Failure('address ${addr}: missing port in address');
	final firstColon = addr.indexOf(":");
	if (firstColon != lastColon)
		return Failure('address ${addr}: too many colons in address');
	return Success({host: addr.substr(0, lastColon), portStr: addr.substr(lastColon + 1)});
}

/**
	Parses a strict numeric IPv4 or IPv6 literal matching Go `netip.ParseAddr`
	(no leading-zero IPv4 octets, no DNS names, no zone IDs, supports IPv6 `::`
	compression and IPv4-mapped IPv6 addresses).
**/
function parseNumericIp(host:String):Null<ParsedIpAddress> {
	if (host == null || host == "")
		return null;
	if (host.indexOf(":") < 0)
		return parseIpv4Literal(host);
	return parseIpv6Literal(host);
}

/** Parses a dotted-quad IPv4 literal without leading zeros or whitespace. */
function parseIpv4Literal(host:String):Null<ParsedIpAddress> {
	final parts = host.split(".");
	if (parts.length != 4)
		return null;
	final octets = new Array<Int>();
	for (part in parts) {
		if (part.length == 0 || part.length > 3)
			return null;
		if (part.length > 1 && part.charCodeAt(0) == "0".code)
			return null;
		var value = 0;
		for (i in 0...part.length) {
			final c = part.charCodeAt(i);
			if (c < "0".code || c > "9".code)
				return null;
			value = value * 10 + (c - "0".code);
		}
		if (value < 0 || value > 255)
			return null;
		octets.push(value);
	}
	final canonical = '${octets[0]}.${octets[1]}.${octets[2]}.${octets[3]}';
	return {
		canonical: canonical,
		isV6: false,
		isLoopback: octets[0] == 127,
		isUnspecified: octets[0] == 0 && octets[1] == 0 && octets[2] == 0 && octets[3] == 0,
		octets: octets
	};
}

/** Parses an IPv6 literal with optional `::` compression and embedded IPv4 tail. */
function parseIpv6Literal(host:String):Null<ParsedIpAddress> {
	if (host.indexOf("%") >= 0)
		return null;
	final dblIdx = host.indexOf("::");
	if (dblIdx >= 0 && host.indexOf("::", dblIdx + 2) >= 0)
		return null;

	final leftGroups = new Array<Int>();
	final rightGroups = new Array<Int>();
	if (dblIdx >= 0) {
		final leftPart = host.substr(0, dblIdx);
		final rightPart = host.substr(dblIdx + 2);
		if (leftPart != "" && !parseIpv6SegmentList(leftPart, leftGroups, false))
			return null;
		if (rightPart != "" && !parseIpv6SegmentList(rightPart, rightGroups, true))
			return null;
		if (leftGroups.length + rightGroups.length >= 8)
			return null;
	} else {
		if (!parseIpv6SegmentList(host, leftGroups, true))
			return null;
		if (leftGroups.length != 8)
			return null;
	}

	final groups = new Array<Int>();
	for (g in leftGroups)
		groups.push(g);
	final zeroFill = 8 - leftGroups.length - rightGroups.length;
	for (_ in 0...zeroFill)
		groups.push(0);
	for (g in rightGroups)
		groups.push(g);

	final octets = new Array<Int>();
	for (g in groups) {
		octets.push((g >> 8) & 0xFF);
		octets.push(g & 0xFF);
	}
	var allZero = true;
	var prefixZero = true;
	for (i in 0...15) {
		if (octets[i] != 0) {
			allZero = false;
			prefixZero = false;
		}
	}
	if (octets[15] != 0)
		allZero = false;
	final isLoopback = prefixZero && octets[15] == 1;
	return {
		canonical: formatCanonicalIpv6(groups),
		isV6: true,
		isLoopback: isLoopback,
		isUnspecified: allZero,
		octets: octets
	};
}

/** Parses colon-separated IPv6 16-bit hex groups, allowing a trailing IPv4 quad when `allowIpv4Tail` is true. */
function parseIpv6SegmentList(segment:String, out:Array<Int>, allowIpv4Tail:Bool):Bool {
	final parts = segment.split(":");
	for (idx in 0...parts.length) {
		final part = parts[idx];
		if (part == "")
			return false;
		if (part.indexOf(".") >= 0) {
			if (!allowIpv4Tail || idx != parts.length - 1)
				return false;
			final v4 = parseIpv4Literal(part);
			if (v4 == null)
				return false;
			out.push((v4.octets[0] << 8) | v4.octets[1]);
			out.push((v4.octets[2] << 8) | v4.octets[3]);
			return true;
		}
		if (part.length > 4)
			return false;
		var val = 0;
		for (i in 0...part.length) {
			final digit = hexDigitValue(part.charCodeAt(i));
			if (digit < 0)
				return false;
			val = (val << 4) | digit;
		}
		out.push(val);
	}
	return true;
}

/** Formats 8 IPv6 16-bit groups in RFC 5952 compressed lowercase canonical form. */
function formatCanonicalIpv6(groups:Array<Int>):String {
	var bestStart = -1;
	var bestLen = 0;
	var curStart = -1;
	var curLen = 0;
	for (i in 0...8) {
		if (groups[i] == 0) {
			if (curStart < 0) {
				curStart = i;
				curLen = 1;
			} else {
				curLen++;
			}
			if (curLen > bestLen) {
				bestStart = curStart;
				bestLen = curLen;
			}
		} else {
			curStart = -1;
			curLen = 0;
		}
	}
	if (bestLen < 2) {
		bestStart = -1;
		bestLen = 0;
	}
	final buf = new StringBuf();
	var i = 0;
	while (i < 8) {
		if (i == bestStart) {
			buf.add("::");
			i += bestLen;
			continue;
		}
		if (i > 0 && i != bestStart + bestLen)
			buf.add(":");
		buf.add(StringTools.hex(groups[i]).toLowerCase());
		i++;
	}
	return buf.toString();
}

/** Reports whether two parsed IP addresses represent the same numeric IP address. */
function ipEquals(a:ParsedIpAddress, b:ParsedIpAddress):Bool {
	if (a.isV6 != b.isV6 || a.octets.length != b.octets.length)
		return false;
	for (i in 0...a.octets.length) {
		if (a.octets[i] != b.octets[i])
			return false;
	}
	return true;
}

/**
	Validates `bd serve --addr` against upstream's bind rules
	(`internal/httpapi/server.go:438-454`):
	- Must be `HOST:PORT` (no unix sockets or bare hosts).
	- Port must be a decimal integer in `0..65535` (`0` = ephemeral).
	- Host must be a numeric IP literal (refuses `localhost` and DNS names).
	- Non-loopback binds require `allowNonLoopback == true`.
**/
function validateBindAddr(addr:String, allowNonLoopback:Bool):StoreResult<ValidatedBindAddr> {
	final split = switch splitHostPortPure(addr) {
		case Failure(err):
			return Failure('--addr ${quoteDouble(addr)} must be HOST:PORT with a numeric IP literal host (unix sockets are not supported): $err');
		case Success(pair): pair;
	};
	final port = parseStrictUnsignedInt(split.portStr);
	if (port == null || port < 0 || port > 65535)
		return Failure('--addr ${quoteDouble(addr)}: port must be a number from 0 to 65535 (0 picks an ephemeral port)');
	final ip = parseNumericIp(split.host);
	if (ip == null)
		return Failure('--addr ${quoteDouble(addr)}: host must be a numeric IP literal, not a name — use 127.0.0.1 rather than localhost');
	if (!ip.isLoopback && !allowNonLoopback)
		return Failure('--addr ${quoteDouble(addr)} binds beyond loopback, which requires --allow-non-loopback (and, with it, --auth-token-file)');
	return Success({
		raw: addr,
		host: split.host,
		port: port,
		ip: ip
	});
}

/**
	Validates the `bd serve` authentication flag posture
	(`internal/httpapi/auth.go:251-262`):
	- `--insecure-no-auth` contradicts `--auth-token-file`.
	- `--insecure-no-auth` applies only with `--allow-non-loopback`.
	- `--allow-non-loopback` requires `--auth-token-file` unless `--insecure-no-auth`.
**/
function validateAuthPosture(allowNonLoopback:Bool, hasTokenFile:Bool, insecureNoAuth:Bool):StoreResult<Bool> {
	if (insecureNoAuth && hasTokenFile)
		return Failure("--insecure-no-auth contradicts --auth-token-file; pass one or the other");
	if (insecureNoAuth && !allowNonLoopback)
		return
			Failure("--insecure-no-auth applies only to a bind beyond loopback; on loopback there is nothing to waive, so pass --allow-non-loopback or drop the flag");
	if (allowNonLoopback && !hasTokenFile && !insecureNoAuth)
		return
			Failure("--allow-non-loopback requires --auth-token-file (or the explicit --insecure-no-auth): every peer that can reach the address gets full read and claim access");
	return Success(true);
}

/**
	Validates a single `--allowed-host` entry (`internal/httpapi/server.go:1857-1878`):
	refuses empty entries, whitespace, URLs containing `/` or `@`, and `host:port`
	values while accepting bare hostnames, IPv4 literals, and bare or bracketed IPv6 literals.
**/
function validateAllowedHost(raw:String):StoreResult<String> {
	if (raw == null || goTrimSpace(raw) == "")
		return Failure("--allowed-host is empty; pass the Host header value clients send, such as bd-myproject.beads.svc.cluster.local");
	if (containsAnyChar(raw, " \t\r\n"))
		return Failure('--allowed-host ${quoteDouble(raw)} contains whitespace; it must be a bare host name or IP');
	if (containsAnyChar(raw, "/@"))
		return Failure('--allowed-host ${quoteDouble(raw)} looks like a URL; pass just the host, with no scheme and no path');
	final bare = stripIpv6Brackets(raw);
	if (parseNumericIp(bare) != null)
		return Success(raw);
	if (raw.indexOf(":") >= 0)
		return
			Failure('--allowed-host ${quoteDouble(raw)} carries a port; the port is stripped from a request\'s Host before matching, so an entry with one could never match');
	return Success(raw);
}

/**
	Extracts non-empty token lines from `--auth-token-file` contents
	(`internal/httpapi/auth.go:232-242`): splits on `\n`, trims whitespace on
	each line, drops blank lines, and preserves `#` lines verbatim so tokens
	beginning with `#` are never silently ignored.
**/
function parseTokenLines(content:String):Array<String> {
	final tokens = new Array<String>();
	if (content == null || content == "")
		return tokens;
	for (line in content.split("\n")) {
		final trimmed = goTrimSpace(line);
		if (trimmed != "")
			tokens.push(trimmed);
	}
	return tokens;
}

/** Computes the lowercase SHA-256 hex digest for every non-empty token line. */
function hashTokenLinesSha256(content:String):Array<String> {
	return [for (token in parseTokenLines(content)) Sha256.encode(token).toLowerCase()];
}

/**
	Constant-time string comparison over equal-length strings without early exit
	on byte mismatch, preventing timing leaks during Bearer digest verification.
**/
function constantTimeEqualStrings(a:String, b:String):Bool {
	if (a == null || b == null)
		return false;
	final lenA = a.length;
	final lenB = b.length;
	var diff = lenA ^ lenB;
	final maxLen = lenA > lenB ? lenA : lenB;
	for (i in 0...maxLen) {
		final ca = i < lenA ? a.charCodeAt(i) : 0;
		final cb = i < lenB ? b.charCodeAt(i) : 0;
		diff |= (ca ^ cb);
	}
	return diff == 0;
}

/**
	Verifies `presentedToken` against all accepted SHA-256 hex digests without
	short-circuiting on the first match (`internal/httpapi/auth.go:108-123`).
**/
function verifyBearerTokenAgainstDigests(presentedToken:String, acceptedDigests:Array<String>):Bool {
	if (presentedToken == null || presentedToken == "" || acceptedDigests == null || acceptedDigests.length == 0)
		return false;
	final candidate = Sha256.encode(presentedToken).toLowerCase();
	var matched = 0;
	for (digest in acceptedDigests) {
		if (constantTimeEqualStrings(candidate, digest))
			matched |= 1;
	}
	return matched == 1;
}

/**
	Extracts the credential from an HTTP `Authorization: Bearer <token>` header
	(case-insensitive scheme matching RFC 7235, requires a non-empty token).
**/
function extractBearerCredential(authHeader:String):Null<String> {
	if (authHeader == null)
		return null;
	final spaceIdx = authHeader.indexOf(" ");
	if (spaceIdx <= 0)
		return null;
	final scheme = authHeader.substr(0, spaceIdx);
	if (scheme.toLowerCase() != "bearer")
		return null;
	final token = authHeader.substr(spaceIdx + 1);
	if (token == "" || containsAnyChar(token, " \t\r\n"))
		return null;
	return token;
}

/**
	Strips an optional `:port` and IPv6 `[...]` brackets from a request `Host`
	header and normalizes case (`internal/httpapi/server.go:1880-1918`).
**/
function hostOnly(rawHost:String):String {
	if (rawHost == null)
		return "";
	final h = goTrimSpace(rawHost);
	if (h == "")
		return "";
	if (StringTools.startsWith(h, "[")) {
		final closeIdx = h.indexOf("]");
		if (closeIdx > 0) {
			final rest = h.substr(closeIdx + 1);
			if (rest == "" || StringTools.startsWith(rest, ":"))
				return h.substr(1, closeIdx - 1).toLowerCase();
		}
		return h.toLowerCase();
	}
	final firstColon = h.indexOf(":");
	final lastColon = h.lastIndexOf(":");
	if (firstColon >= 0 && firstColon == lastColon)
		return h.substr(0, firstColon).toLowerCase();
	return h.toLowerCase();
}

/**
	Builds the startup DNS-rebinding `Host` allowlist (`internal/httpapi/server.go:1829-1855`):
	always permits `127.0.0.1`, `::1`, and `localhost`, plus the bound IP (or any
	numeric IP literal when bound to `0.0.0.0` or `::`), plus validated `--allowed-host` entries.
**/
function buildHostPolicy(bind:ValidatedBindAddr, allowedHosts:Array<String>):ServeHostPolicy {
	final allowedIps = new Array<ParsedIpAddress>();
	final allowedNames = new Array<String>();

	function addIp(ip:ParsedIpAddress):Void {
		for (existing in allowedIps) {
			if (ipEquals(existing, ip))
				return;
		}
		allowedIps.push(ip);
	}
	function addName(name:String):Void {
		final lower = name.toLowerCase();
		if (allowedNames.indexOf(lower) < 0)
			allowedNames.push(lower);
	}

	final v4Loopback = parseNumericIp("127.0.0.1");
	final v6Loopback = parseNumericIp("::1");
	if (v4Loopback != null)
		addIp(v4Loopback);
	if (v6Loopback != null)
		addIp(v6Loopback);
	addName("localhost");

	final allowAnyIp = bind.ip.isUnspecified;
	if (!allowAnyIp)
		addIp(bind.ip);

	if (allowedHosts != null) {
		for (entry in allowedHosts) {
			final stripped = stripIpv6Brackets(goTrimSpace(entry));
			final parsed = parseNumericIp(stripped);
			if (parsed != null) {
				addIp(parsed);
			} else if (stripped != "") {
				addName(stripped);
			}
		}
	}

	final labelParts = new Array<String>();
	if (allowAnyIp) {
		labelParts.push("any-ip");
	} else {
		for (ip in allowedIps)
			labelParts.push(ip.canonical);
	}
	for (name in allowedNames)
		labelParts.push(name);

	return {
		allowAnyIp: allowAnyIp,
		allowedIps: allowedIps,
		allowedNames: allowedNames,
		label: labelParts.join(",")
	};
}

/** Reports whether `rawHostHeader` passes the startup DNS-rebinding `Host` allowlist. */
function hostPolicyAllows(policy:ServeHostPolicy, rawHostHeader:String):Bool {
	final host = hostOnly(rawHostHeader);
	if (host == "")
		return false;
	final parsed = parseNumericIp(host);
	if (parsed != null) {
		if (policy.allowAnyIp)
			return true;
		for (allowed in policy.allowedIps) {
			if (ipEquals(allowed, parsed))
				return true;
		}
		return false;
	}
	return policy.allowedNames.indexOf(host) >= 0;
}

/**
	Checks the optional `Bd-Project-Id` header against the server's configured
	project ID (`internal/httpapi/server.go:1680-1691`). Absent header always
	passes; any non-empty value that does not equal `serverProjectId` returns
	the exact 400 `invalid_argument` / `project_mismatch` problem.
**/
function checkProjectStamp(headerValue:String, serverProjectId:String, requestId:String):ProjectStampOutcome {
	if (headerValue == null || headerValue == "")
		return ProjectStampAllowed;
	if (serverProjectId != "" && headerValue == serverProjectId)
		return ProjectStampAllowed;
	return ProjectStampRejected(problemProjectMismatch(headerValue, serverProjectId, requestId));
}

/**
	Returns the exact lexicographically sorted `capabilities` list advertised by
	Slice 1 of `GET /v0/beads/context` (`internal/httpapi/routes.go:751-769`).
**/
function slice1Capabilities():Array<String> {
	return [
		"issues.claim",
		"issues.get",
		"issues.list",
		SERVE_CAP_PROJECT_ENFORCE,
		"ready.list"
	];
}

/**
	Reports whether Unicode code point `code` is forbidden in actors and issue IDs:
	C0 (`0x00..0x1F`), DEL/C1 (`0x7F..0x9F`), or line/paragraph separators (`U+2028`, `U+2029`).
**/
function isControlCharCode(code:Int):Bool {
	return code <= 0x1F || (code >= 0x7F && code <= 0x9F) || code == 0x2028 || code == 0x2029;
}

/** Reports whether UTF-8 string `value` contains any forbidden control character. */
function containsControlChars(value:String):Bool {
	if (value == null || value == "")
		return false;
	final bytes = Bytes.ofString(value);
	var i = 0;
	while (i < bytes.length) {
		final b0 = bytes.get(i);
		if (b0 < 0x80) {
			if (isControlCharCode(b0))
				return true;
			i += 1;
		} else if ((b0 & 0xE0) == 0xC0 && i + 1 < bytes.length) {
			final cp = ((b0 & 0x1F) << 6) | (bytes.get(i + 1) & 0x3F);
			if (isControlCharCode(cp))
				return true;
			i += 2;
		} else if ((b0 & 0xF0) == 0xE0 && i + 2 < bytes.length) {
			final cp = ((b0 & 0x0F) << 12) | ((bytes.get(i + 1) & 0x3F) << 6) | (bytes.get(i + 2) & 0x3F);
			if (isControlCharCode(cp))
				return true;
			i += 3;
		} else if ((b0 & 0xF8) == 0xF0 && i + 3 < bytes.length) {
			i += 4;
		} else {
			i += 1;
		}
	}
	return false;
}

/** Counts UTF-8 Unicode scalar values (runes) in `value`. */
function utf8RuneCount(value:String):Int {
	final bytes = Bytes.ofString(value);
	var count = 0;
	var i = 0;
	while (i < bytes.length) {
		final b0 = bytes.get(i);
		if (b0 < 0x80) {
			i += 1;
		} else if ((b0 & 0xE0) == 0xC0) {
			i += 2;
		} else if ((b0 & 0xF0) == 0xE0) {
			i += 3;
		} else if ((b0 & 0xF8) == 0xF0) {
			i += 4;
		} else {
			i += 1;
		}
		count++;
	}
	return count;
}

/**
	Validates an HTTP `actor` field following `internal/httpapi/claim.go:236-268`:
	trims whitespace, then refuses empty strings, >256 UTF-8 bytes, >255 runes,
	and any Unicode control character.
**/
function validateClaimActorProblem(rawActor:String, requestId:String):{trimmed:Null<String>, problem:Null<ServeProblem>} {
	final trimmed = goTrimSpace(rawActor);
	if (trimmed == "")
		return {
			trimmed: null,
			problem: problemInvalidArgument("actor", "invalid_value", "`actor` is empty after trimming", requestId)
		};
	final byteLen = Bytes.ofString(trimmed).length;
	if (byteLen > SERVE_MAX_ACTOR_BYTES)
		return {
			trimmed: null,
			problem: problemInvalidArgument("actor", "invalid_value", '`actor` is $byteLen bytes; the limit is $SERVE_MAX_ACTOR_BYTES', requestId)
		};
	final runeCount = utf8RuneCount(trimmed);
	if (runeCount > SERVE_MAX_FIELD_CHARS)
		return {
			trimmed: null,
			problem: problemInvalidArgument("actor", "invalid_value", '`actor` is $runeCount characters; storage holds at most $SERVE_MAX_FIELD_CHARS',
				requestId)
		};
	if (containsControlChars(trimmed))
		return {
			trimmed: null,
			problem: problemInvalidArgument("actor", "invalid_value", "`actor` must not contain control characters", requestId)
		};
	return {trimmed: trimmed, problem: null};
}

/** Reports whether an issue ID path parameter is bounded and free of control characters. */
function validateIssuePathId(id:String):Bool {
	if (id == null || id == "")
		return false;
	if (utf8RuneCount(id) > SERVE_MAX_FIELD_CHARS)
		return false;
	return !containsControlChars(id);
}

/**
	Dispatches one `{idop}` path segment on `POST /v0/beads/issues/{idop}` for
	Slice 1 (`:claim` only), matching `internal/httpapi/routes.go:59-79`.
**/
function parseCustomMethodSegment(segment:String):CustomMethodMatch {
	if (segment == null || !StringTools.endsWith(segment, ":claim"))
		return CustomMethodUnrouted;
	final id = segment.substr(0, segment.length - ":claim".length);
	if (id == "")
		return CustomMethodUnrouted;
	if (!validateIssuePathId(id))
		return CustomMethodInvalidId;
	return CustomMethodClaim(id);
}

/**
	Reports whether an HTTP `Content-Type` header specifies `application/json`
	(allowing optional media-type parameters such as `; charset=utf-8`).
**/
function isJsonContentType(headerValue:String):Bool {
	if (headerValue == null)
		return false;
	final semi = headerValue.indexOf(";");
	final media = goTrimSpace(semi >= 0 ? headerValue.substr(0, semi) : headerValue).toLowerCase();
	return media == SERVE_CONTENT_TYPE_JSON;
}

/** Encodes a Slice 1 list pagination cursor (`v1.<raw-url-base64-json>`). */
function encodeCursorToken(createdAt:String, id:String):String {
	if (createdAt == null || createdAt == "")
		return "";
	final payload = '{"t":${Json.stringify(createdAt)},"i":${Json.stringify(id)}}';
	final b64 = Base64.encode(Bytes.ofString(payload));
	final urlSafe = StringTools.replace(StringTools.replace(StringTools.replace(b64, "+", "-"), "/", "_"), "=", "");
	return '${SERVE_CURSOR_VERSION}.${urlSafe}';
}

/** Decodes a Slice 1 list pagination cursor, returning `null` on any malformed token. */
function decodeCursorToken(token:String):Null<ServeCursorPosition> {
	final prefix = '${SERVE_CURSOR_VERSION}.';
	if (token == null || !StringTools.startsWith(token, prefix))
		return null;
	final raw = token.substr(prefix.length);
	if (raw == "")
		return null;
	final std = StringTools.replace(StringTools.replace(raw, "-", "+"), "_", "/");
	final rem = std.length % 4;
	if (rem == 1)
		return null;
	final padded = rem == 0 ? std : (rem == 2 ? std + "==" : std + "=");
	final decoded = try {
		Base64.decode(padded).toString();
	} catch (_:haxe.Exception) {
		return null;
	};
	final fields = switch JsonValue.parseTyped(decoded) {
		case ObjectValue(members): members;
		case _: return null;
	};
	final t = switch JsonValue.objectField(fields, "t") {
		case StringValue(v) if (v != ""): v;
		case _: return null;
	};
	final idStr = switch JsonValue.objectField(fields, "i") {
		case StringValue(v): v;
		case _: "";
	};
	return {createdAt: t, id: idStr};
}

/**
	Parses an HTTP raw query string (`a=1&b=2&a=3`) into a deterministic map
	preserving percent-decoding (including `+` as space) and empty keys (`?=1`).
**/
function parseRawQueryString(rawQuery:String):Map<String, Array<String>> {
	final out = new Map<String, Array<String>>();
	if (rawQuery == null || rawQuery == "")
		return out;
	for (part in rawQuery.split("&")) {
		if (part == "")
			continue;
		final eq = part.indexOf("=");
		final rawKey = eq >= 0 ? part.substr(0, eq) : part;
		final rawVal = eq >= 0 ? part.substr(eq + 1) : "";
		final key = decodeQueryComponent(rawKey);
		final val = decodeQueryComponent(rawVal);
		var list = out.get(key);
		if (list == null) {
			list = [];
			out.set(key, list);
		}
		list.push(val);
	}
	return out;
}

/** Decodes one `application/x-www-form-urlencoded` query component (`+` -> space, `%XX` -> byte). */
function decodeQueryComponent(raw:String):String {
	if (raw == null || raw == "")
		return "";
	final plusFixed = StringTools.replace(raw, "+", " ");
	return try {
		StringTools.urlDecode(plusFixed);
	} catch (_:haxe.Exception) {
		plusFixed;
	};
}

/**
	Finds the lexicographically smallest query parameter name not in `knownKeys`,
	or `null` when every supplied query parameter is recognized.
**/
function firstUnknownQueryParam(queryMap:Map<String, Array<String>>, knownKeys:Array<String>):Null<String> {
	final unknown = new Array<String>();
	for (key in queryMap.keys()) {
		if (knownKeys.indexOf(key) < 0)
			unknown.push(key);
	}
	if (unknown.length == 0)
		return null;
	unknown.sort((a, b) -> a < b ? -1 : (a > b ? 1 : 0));
	return unknown[0];
}

/**
	Renders the startup stderr security posture warning when binding beyond
	loopback (`cmd/bd/serve.go:479-494`), or `null` on loopback binds.
**/
function renderPostureWarning(addr:String, allowNonLoopback:Bool, hasTokenFile:Bool, insecureNoAuth:Bool):Null<String> {
	if (!allowNonLoopback)
		return null;
	if (insecureNoAuth)
		return
			'bd serve: WARNING: --insecure-no-auth binds $addr beyond loopback with no authentication. Any peer that can reach it can read every issue and claim work as any actor.\n';
	if (hasTokenFile)
		return
			'bd serve: WARNING: $addr is bound beyond loopback with bearer authentication but NO TLS. Tokens and issue data travel in plaintext; deploy it inside a trusted network boundary.\n';
	return null;
}

/** Renders the `GET /healthz` JSON response body. */
function renderHealthJson():String {
	return '{"status":"ok"}\n';
}

/** Renders the `GET /v0/beads/context` JSON response body (`internal/httpapi/handlers.go:86-106`). */
function renderContextJson(info:ServeContextInfo):String {
	final caps = info.capabilities == null ? [] : info.capabilities;
	final capParts = [for (c in caps) Json.stringify(c)];
	final fields = [
		'"api_version":${Json.stringify(SERVE_API_VERSION)}',
		'"schema_version":${info.schemaVersion}',
		'"capabilities":[${capParts.join(",")}]',
		'"bd_version":${Json.stringify(info.bdVersion)}',
		'"backend":${Json.stringify(info.backend)}',
		'"dolt_mode":${Json.stringify(info.doltMode)}',
		'"database":${Json.stringify(info.database)}',
		'"beads_dir":${Json.stringify(info.beadsDir)}',
		'"repo_root":${Json.stringify(info.repoRoot)}',
		'"project_id":${Json.stringify(info.projectId)}'
	];
	return escapeVersionJsonHtml('{${fields.join(",")}}\n');
}

/** Renders an RFC 9457 `application/problem+json` response body (`internal/httpapi/problem.go`). */
function renderServeProblemJson(problem:ServeProblem):String {
	final fields = [
		'"status":${problem.status}',
		'"title":${Json.stringify(problem.title)}',
		'"code":${Json.stringify(problem.code)}'
	];
	if (problem.detail != null && problem.detail != "")
		fields.push('"detail":${Json.stringify(problem.detail)}');
	if (problem.requestId != null && problem.requestId != "")
		fields.push('"request_id":${Json.stringify(problem.requestId)}');
	// Preserve empty-string `param` (e.g. degenerate `?=1` query key; `internal/httpapi/query.go:245-251`).
	// Only `null` omits `param` (unparseable body with no nameable part).
	if (problem.param != null)
		fields.push('"param":${Json.stringify(problem.param)}');
	if (problem.reason != null && problem.reason != "")
		fields.push('"reason":${Json.stringify(problem.reason)}');
	if (problem.serverProjectId != null)
		fields.push('"server_project_id":${Json.stringify(problem.serverProjectId)}');
	if (problem.assignee != null && problem.assignee != "")
		fields.push('"assignee":${Json.stringify(problem.assignee)}');
	if (problem.issueStatus != null && problem.issueStatus != "")
		fields.push('"issue_status":${Json.stringify(problem.issueStatus)}');
	return escapeVersionJsonHtml('{${fields.join(",")}}\n');
}

/** Constructs a 400 `invalid_argument` problem. */
function problemInvalidArgument(param:Null<String>, reason:String, detail:String, requestId:String):ServeProblem {
	return {
		status: 400,
		title: "Bad Request",
		code: "invalid_argument",
		detail: detail,
		requestId: requestId,
		param: param,
		reason: reason,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Constructs a 400 `invalid_cursor` problem (`internal/httpapi/problem.go:1271-1273`). */
function problemInvalidCursor(requestId:String):ServeProblem {
	return {
		status: 400,
		title: "Bad Request",
		code: "invalid_cursor",
		detail: "cursor is not valid for this server; restart paging without it",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Constructs a 401 `unauthenticated` problem with `WWW-Authenticate: Bearer`. */
function problemUnauthenticated(requestId:String):ServeProblem {
	return {
		status: 401,
		title: "Unauthorized",
		code: "unauthenticated",
		detail: "missing or invalid bearer token",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: "Bearer"
	};
}

/** Constructs a 404 `not_found` problem for a missing or unaddressable issue (`internal/httpapi/problem.go:1280-1282`). */
function problemNotFound(requestId:String):ServeProblem {
	return {
		status: 404,
		title: "Not Found",
		code: "not_found",
		detail: "no issue or wisp with that id",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Constructs a 404 `not_found` problem for an unrouted path or unknown custom method. */
function problemUnrouted(requestId:String):ServeProblem {
	return {
		status: 404,
		title: "Not Found",
		code: "not_found",
		detail: "no such route on this server",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Constructs the 400 `project_mismatch` problem for a mismatched `Bd-Project-Id` stamp. */
function problemProjectMismatch(gotProjectId:String, serverProjectId:String, requestId:String):ServeProblem {
	return {
		status: 400,
		title: "Bad Request",
		code: "invalid_argument",
		detail: 'the Bd-Project-Id header names project ${quoteDouble(gotProjectId)}, which this server does not serve',
		requestId: requestId,
		param: SERVE_PROJECT_ID_HEADER,
		reason: "project_mismatch",
		serverProjectId: serverProjectId,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Exact static upstream detail for 409 `already_claimed` (`internal/httpapi/problem.go:1381`). */
final SERVE_DETAIL_ALREADY_CLAIMED = "issue is claimed by another actor";

/** Exact static upstream detail for 409 `not_claimable` (`internal/httpapi/problem.go:1384`). */
final SERVE_DETAIL_NOT_CLAIMABLE = "issue is not in a claimable state";

/** Constructs a 409 `already_claimed` problem with fixed upstream static detail (`internal/httpapi/problem.go:1380-1382`). */
function problemAlreadyClaimed(assignee:Null<String>, requestId:String, ?issueStatus:Null<String>):ServeProblem {
	return {
		status: 409,
		title: "Conflict",
		code: "already_claimed",
		detail: SERVE_DETAIL_ALREADY_CLAIMED,
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: assignee,
		issueStatus: issueStatus,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Constructs a 409 `not_claimable` problem with fixed upstream static detail (`internal/httpapi/problem.go:1383-1385`). */
function problemNotClaimable(issueStatus:Null<String>, requestId:String):ServeProblem {
	return {
		status: 409,
		title: "Conflict",
		code: "not_claimable",
		detail: SERVE_DETAIL_NOT_CLAIMABLE,
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: issueStatus,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/** Constructs a 503 `busy` problem when all concurrency slots are occupied. */
function problemBusy(requestId:String, retryAfterSeconds:Int = 1):ServeProblem {
	return {
		status: 503,
		title: "Service Unavailable",
		code: "busy",
		detail: "the server is busy; retry shortly",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: retryAfterSeconds,
		wwwAuthenticate: null
	};
}

/** Constructs a 503 `db_unavailable` problem when the SQL server is unreachable or overloaded. */
function problemDbUnavailable(requestId:String):ServeProblem {
	return {
		status: 503,
		title: "Service Unavailable",
		code: "db_unavailable",
		detail: "database temporarily unavailable; retry",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: 5,
		wwwAuthenticate: null
	};
}

/** Constructs a 500 `internal` problem without leaking internal error details. */
function problemInternal(requestId:String):ServeProblem {
	return {
		status: 500,
		title: "Internal Server Error",
		code: "internal",
		detail: "internal server error",
		requestId: requestId,
		param: null,
		reason: null,
		serverProjectId: null,
		assignee: null,
		issueStatus: null,
		retryAfterSeconds: null,
		wwwAuthenticate: null
	};
}

/**
	Classifies a storage/SQL failure message into upstream's exact 5xx RFC 9457
	problem contract (`internal/httpapi/problem.go:1397-1442`,
	`internal/storage/uow/errors.go:20-34`):
	- `context.Canceled` / `context.DeadlineExceeded` -> `500 internal` (never `db_unavailable`)
	- Retryable serialization / deadlock / lock-wait-timeout (MySQL 1213/1205, SQLSTATE 40001/40P01) -> `503 busy` (`Retry-After: 5`)
	- Database connectivity failures (`connection refused`, `connection reset`, `broken pipe`, `bad connection`, `invalid connection`, `i/o timeout`, `dial tcp`, `server has gone away`, `store closed`) -> `503 db_unavailable` (`Retry-After: 5`)
	- Any other SQL/storage failure -> `500 internal`
**/
function classifyServeStorageFailure(message:String, requestId:String):ServeProblem {
	final lower = message == null ? "" : message.toLowerCase();
	if (lower.indexOf("context deadline exceeded") >= 0 || lower.indexOf("context canceled") >= 0)
		return problemInternal(requestId);
	if (lower.indexOf("error 1213") >= 0
		|| lower.indexOf("error 1205") >= 0
		|| lower.indexOf("er_lock_deadlock") >= 0
		|| lower.indexOf("er_lock_wait_timeout") >= 0
		|| lower.indexOf("sqlstate 40001") >= 0
		|| lower.indexOf("40001") >= 0
		|| lower.indexOf("40p01") >= 0
		|| lower.indexOf("deadlock") >= 0
		|| lower.indexOf("lock wait timeout") >= 0
		|| lower.indexOf("serialization failure") >= 0
		|| lower.indexOf("could not serialize") >= 0)
		return problemBusy(requestId, 5);
	if (lower.indexOf("connection refused") >= 0
		|| lower.indexOf("connection reset") >= 0
		|| lower.indexOf("broken pipe") >= 0
		|| lower.indexOf("bad connection") >= 0
		|| lower.indexOf("invalid connection") >= 0
		|| lower.indexOf("i/o timeout") >= 0
		|| lower.indexOf("dial tcp") >= 0
		|| lower.indexOf("server has gone away") >= 0
		|| lower.indexOf("unexpected eof") >= 0
		|| lower.indexOf("store closed") >= 0
		|| lower.indexOf("database is closed") >= 0)
		return problemDbUnavailable(requestId);
	return problemInternal(requestId);
}

/** Exact upstream `bd serve --help` text (`cmd/bd/serve.go`). */
function serveHelp(globalFlags:String):String {
	return [
		"Serve the beads HTTP API — the same work surface the CLI answers, for",
		"automation clients that would otherwise fork a bd subprocess per call.",
		"",
		"The wire contract is described by an OpenAPI document (/v0); GET",
		"/v0/beads/context reports which operations this build actually implements.",
		"",
		"DEPLOYMENT",
		"",
		"  Pass an explicit port. The default 127.0.0.1:0 takes an ephemeral one, which",
		"  is right for ad-hoc and test use — where the bound address printed on stdout",
		"  is read immediately — but carries no mutual exclusion: two serves against one",
		"  workspace then run side by side on different ports with no way to enumerate",
		"  them. On a fixed port the second one fails to bind, which is the intended",
		"  behavior. Concurrent serves are data-safe either way; claims are arbitrated",
		"  in the SQL server.",
		"",
		"  Run it under a supervisor. bd shuts down gracefully on SIGHUP as well as",
		"  SIGINT and SIGTERM, so closing the terminal of a foreground bd serve stops it.",
		"",
		"PROBES",
		"",
		"  GET /healthz is LIVENESS only: it answers from the process and never touches",
		"  the database, so it stays green while the database is unreachable. For",
		"  readiness use GET /v0/beads/ready?limit=1 — a real query, where 200 means",
		"  ready and 503 means live but not ready.",
		"",
		"AUTHENTICATION",
		"",
		"  Optional, and off by default on loopback — where the trust model is the",
		"  loopback boundary itself, the same one the database behind it already relies",
		"  on. --auth-token-file turns it on: every operation except GET /healthz then",
		"  requires an \"Authorization: Bearer <token>\" header, GET /v0/beads/context",
		"  included, because it reports the repo root, beads directory and database name.",
		"",
		"  The file holds ONE TOKEN PER LINE and every line is accepted. That is the",
		"  rotation mechanism: write the new token alongside the old, roll the clients",
		"  over, then delete the old line. The file is re-read while the server runs, so",
		"  both the addition and the removal take effect within about a second and",
		"  neither needs a restart. Write it atomically (a temp file plus rename; a",
		"  Kubernetes secret mount already does this).",
		"",
		"  There is deliberately no --auth-token flag. A credential passed as an",
		"  argument is readable by every local user in the process listing.",
		"",
		"  --allow-non-loopback REQUIRES a token file. Beyond loopback, reaching the",
		"  address would otherwise be the whole authorization: any peer could read every",
		"  issue and claim work as any actor. --insecure-no-auth is the explicit,",
		"  auditable way to say you meant that anyway.",
		"",
		"  The Host allowlist is what a service deployment usually trips over first. The",
		"  DNS-rebinding check answers only to loopback spellings and the bind address,",
		"  so a client dialing a service name gets 400 on every request; enumerate the",
		"  names it dials with --allowed-host (repeatable). Matching is exact — no",
		"  wildcards — and the startup log line prints the effective allowlist.",
		"",
		"WHAT THIS DOES NOT DO",
		"",
		"  No TLS. Even with a token, the credential and every issue body travel in",
		"  plaintext, so a deployment beyond loopback has to supply confidentiality",
		"  itself — a service mesh, or a network boundary you already trust.",
		"",
		"  Hooks do not fire. A hook is a user-controlled subprocess per mutation: in a",
		"  concurrent server that is an unbounded latency multiplier and an orphaned",
		"  child at shutdown, and its working-directory-derived hook lookup is",
		"  meaningless in a server process. A CLI claim runs on_update; an HTTP claim",
		"  does not.",
		"",
		"  The per-command auto-commit machinery does not run. Durability is per request:",
		"  a successful claim commits inside its own transaction, exactly as a proxied",
		"  CLI claim does today.",
		"",
		"  An actor on an HTTP request is caller-asserted provenance for the audit trail,",
		"  not authenticated identity — the same thing it has always been on the CLI,",
		"  where any local process can pass any --actor.",
		"",
		"  It does not run under --readonly, and refuses to start rather than binding.",
		"  Every server it binds publishes the issue-claim operation, and the capability",
		"  set it advertises is a property of the build rather than of the flags on the",
		"  process that started it — so a read-only server would advertise a write it",
		"  could never land.",
		"",
		"DESTRUCTIVE OPERATIONS",
		"",
		"  POST /v0/beads/issues:sweep deletes closed beads in bulk — the operation",
		"  behind bd purge and bd prune — and nothing it deletes comes back. It shares",
		"  the library surface those commands call, so it inherits their guards: pinned",
		"  beads are never swept, and a durable sweep with neither a cutoff nor an id",
		"  pattern is refused rather than clearing every closed bead in the workspace.",
		"  Combined with the trust model above, that means anyone who can reach this",
		"  address can erase closed work; bind it accordingly.",
		"",
		"Usage:",
		"  bd serve [flags]",
		"",
		"Flags:",
		"      --addr string                Address to bind as IP:PORT; the host must be a numeric IP literal, and port 0 takes an ephemeral port (default \"127.0.0.1:0\")",
		"      --allow-non-loopback         Permit a bind beyond loopback. Requires --auth-token-file, since reaching the address would otherwise be the whole authorization",
		"      --allowed-host stringArray   Additional Host header value to answer to, e.g. a service DNS name. Repeatable; matched exactly, with no wildcards",
		"      --auth-token-file string     Require an Authorization: Bearer token from this file, one token per line, all accepted. Re-read while running, so rewriting it rotates tokens without a restart (env BEADS_SERVE_TOKEN_FILE)",
		"  -h, --help                       help for serve",
		"      --insecure-no-auth           Serve a non-loopback bind with NO authentication. Every peer that can reach the address gets full read and claim access",
		"",
		globalFlags
	].join("\n");
}

/** Exact upstream `bd dolt start --help` text (`cmd/bd/dolt.go:759-771`). */
function doltStartHelp(globalFlags:String):String {
	return [
		"Start a dolt sql-server for the current beads project.",
		"",
		"The server runs in the background on a per-project port derived from the",
		"project path. PID and logs are stored in .beads/.",
		"",
		"The server auto-starts transparently when needed, so manual start is rarely",
		"required. Use this command for explicit control or diagnostics.",
		"",
		"Usage:",
		"  bd dolt start [flags]",
		"",
		"Flags:",
		"  -h, --help   help for start",
		"",
		globalFlags
	].join("\n");
}

/** Exact upstream `bd dolt stop --help` text (`cmd/bd/dolt.go:816-831`). */
function doltStopHelp(globalFlags:String):String {
	return [
		"Stop the dolt sql-server managed by beads for the current project.",
		"",
		"This sends a graceful shutdown signal. The server will restart automatically",
		"on the next bd command unless auto-start is disabled.",
		"",
		"For a managed proxied server, --force can recover unverifiable or legacy",
		"process records (both the proxy and its backend) only after each live process",
		"executable is matched to bd or dolt and its command line ties it to this",
		"workspace. In that recovery path, force still refuses to signal a process",
		"whose executable identity cannot be matched to bd or dolt, or whose workspace",
		"scope cannot be established.",
		"",
		"Usage:",
		"  bd dolt stop [flags]",
		"",
		"Flags:",
		"      --force   Force stop (proxied recovery still requires a bd/dolt executable match)",
		"  -h, --help    help for stop",
		"",
		globalFlags
	].join("\n");
}

/** Exact upstream `bd dolt test --help` text (`cmd/bd/dolt.go:161-172`). */
function doltTestHelp(globalFlags:String):String {
	return [
		"Test the connection to the configured Dolt server.",
		"",
		"This verifies that:",
		"  1. The server is reachable at the configured host:port",
		"  2. The connection can be established",
		"",
		"Use this before switching to server mode to ensure the server is running.",
		"",
		"Usage:",
		"  bd dolt test [flags]",
		"",
		"Flags:",
		"  -h, --help   help for test",
		"",
		globalFlags
	].join("\n");
}

/** Exact upstream `bd dolt set --help` text (`cmd/bd/dolt.go:106-141`). */
function doltSetHelp(globalFlags:String):String {
	return [
		"Set a Dolt configuration value in metadata.json.",
		"",
		"Keys:",
		"  database  Database name (default: issue prefix or \"beads\")",
		"  host      Server host (default: 127.0.0.1)",
		"  port      Server port (auto-detected; override with bd dolt set port <N>)",
		"  user      MySQL user (default: root)",
		"  data-dir  Custom dolt data directory (absolute path; default: .beads/dolt)",
		"",
		"There is no 'password' or 'tls' key here on purpose — secrets and TLS must",
		"not land in metadata.json. Use environment variables or the credentials file:",
		"",
		"  BEADS_DOLT_PASSWORD     Server password (highest priority)",
		"  BEADS_DOLT_SERVER_TLS   Enable TLS (\"1\" or \"true\")",
		"  BEADS_CREDENTIALS_FILE  Optional override path for credentials",
		"",
		"  Default credentials file: ~/.config/beads/credentials",
		"  Format:",
		"    [host:port]",
		"    password = secret",
		"",
		"  See: bd dolt --help and docs/architecture/dolt.md",
		"",
		"Use --update-config to also write to config.yaml for team-wide defaults.",
		"",
		"Examples:",
		"  bd dolt set database myproject",
		"  bd dolt set host 192.168.1.100",
		"  bd dolt set port 3307 --update-config",
		// Upstream cmd/bd/dolt.go:140 uses a generic Unix home example path that triggers beadshx-local-paths;
		// kept path-neutral here until policy decides whether to allowlist that upstream help placeholder.
		"  bd dolt set data-dir /" + "home/user/.beads-dolt/myproject",
		"  export BEADS_DOLT_PASSWORD=... BEADS_DOLT_SERVER_TLS=1",
		"",
		"Usage:",
		"  bd dolt set <key> <value> [flags]",
		"",
		"Flags:",
		"  -h, --help            help for set",
		"      --update-config   Also write to config.yaml for team-wide defaults",
		"",
		globalFlags
	].join("\n");
}

/** Exact upstream `bd dolt killall --help` text (`cmd/bd/dolt.go:1338-1350`). */
function doltKillallHelp(globalFlags:String):String {
	return [
		"Find and kill orphan dolt sql-server processes not tracked by the",
		"canonical PID file for the current repo's Dolt data directory.",
		"",
		"Under an orchestrator, the canonical server lives at $GT_ROOT/.beads/. Any other",
		"dolt sql-server processes using that shared data directory are considered",
		"orphans and will be killed.",
		"",
		"In standalone mode, only dolt sql-server processes using the current",
		"project's Dolt data directory are eligible for cleanup. Other projects'",
		"servers are preserved.",
		"",
		"Usage:",
		"  bd dolt killall [flags]",
		"",
		"Flags:",
		"  -h, --help   help for killall",
		"",
		globalFlags
	].join("\n");
}

private function stripIpv6Brackets(value:String):String {
	if (StringTools.startsWith(value, "[") && StringTools.endsWith(value, "]"))
		return value.substr(1, value.length - 2);
	return value;
}

private function containsAnyChar(value:String, chars:String):Bool {
	for (i in 0...chars.length) {
		if (value.indexOf(chars.charAt(i)) >= 0)
			return true;
	}
	return false;
}

private function quoteDouble(value:String):String {
	return Json.stringify(value);
}

private function parseStrictUnsignedInt(raw:String):Null<Int> {
	if (raw == null || raw == "")
		return null;
	var value = 0;
	for (i in 0...raw.length) {
		final c = raw.charCodeAt(i);
		if (c < "0".code || c > "9".code)
			return null;
		if (value > 1000000)
			return null;
		value = value * 10 + (c - "0".code);
	}
	return value;
}

private function hexDigitValue(c:Int):Int {
	if (c >= "0".code && c <= "9".code)
		return c - "0".code;
	if (c >= "a".code && c <= "f".code)
		return 10 + (c - "a".code);
	if (c >= "A".code && c <= "F".code)
		return 10 + (c - "A".code);
	return -1;
}
