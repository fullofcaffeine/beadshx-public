package beadshx.store;

import beadshx.nativeextern.bytes.BytesPkg;
import beadshx.nativeextern.net.Conn;
import beadshx.nativeextern.net.NetPkg;
import beadshx.nativeextern.time.Duration;
import beadshx.nativeextern.time.TimePkg;

/** Outcome of `ServerProbe.probeSqlServer`, matching `doltserver.ProbeSQLServer`. */
enum SqlServerProbeOutcome {
	/** Dial succeeded; `greeted` reports whether any MySQL handshake bytes arrived before close. */
	ProbeReachable(greeted:Bool);

	/** Dial failed within the timeout with the platform dial error text. */
	ProbeUnreachable(errorText:String);
}

/**
	Haxe port of upstream `doltserver.DrainAndCloseProbe`, `ProbeSQLServer` and
	`dolt.ResolveSocketTransport` (`internal/doltserver/probe.go`,
	`internal/storage/dolt/store.go:1640-1652`).

	Why: closing a raw socket before reading Dolt's MySQL handshake causes the
	OS to send a TCP RST, which Dolt treats as an aborted handshake. Draining
	the greeting before `Close()` sends a clean FIN, and probing a configured
	Unix socket before falling back to TCP keeps unavailable sockets from
	blocking reachable TCP servers.
**/
@:goNative
final class ServerProbe {
	/**
		Upstream `doltserver.DrainAndCloseProbe`: reads up to 1024 bytes with a
		100ms deadline, drains any remaining bytes with a 10ms deadline, and
		always closes `conn`. Returns whether any greeting bytes arrived.
	**/
	public static function drainAndCloseProbe(conn:Conn):Bool {
		final initialWait = TimePkg.parseDuration("100ms").value1;
		final drainWait = TimePkg.parseDuration("10ms").value1;
		final buffer = BytesPkg.repeat(BytesPkg.newBufferString("\x00").bytes(), 1024);
		var greeted = false;
		try {
			conn.setReadDeadline(TimePkg.now().add(initialWait));
			final first = conn.read(buffer);
			greeted = first.value2 == null && first.value1 > 0;
			if (greeted) {
				conn.setReadDeadline(TimePkg.now().add(drainWait));
				while (conn.read(buffer).value2 == null) {}
			}
		} catch (_:haxe.Exception) {}
		conn.close();
		return greeted;
	}

	/**
		Upstream `doltserver.ProbeSQLServer`: dials `network`/`address` with
		`timeout`, drains and closes on success, and reports reachability.
	**/
	public static function probeSqlServer(network:String, address:String, timeout:Duration):SqlServerProbeOutcome {
		final dialed = NetPkg.dialTimeout(network, address, timeout);
		final error = dialed.value2;
		if (error != null)
			return ProbeUnreachable(error.text());
		final conn = dialed.value1;
		return ProbeReachable(conn != null && drainAndCloseProbe(conn));
	}

	/**
		Upstream `dolt.ResolveSocketTransport` (`internal/storage/dolt/store.go:1640-1652`):
		returns `""` to use TCP only when `socket` is configured, unreachable,
		and `host:port` answers the TCP probe (emitting upstream's debug line via
		`debugLog` when provided). Returns `socket` unchanged otherwise so the
		socket-specific unreachable error surfaces when both transports are down.
	**/
	public static function resolveSocketTransport(socket:String, host:String, port:Int, timeout:Duration, ?debugLog:String->Void):String {
		if (socket == "")
			return "";
		if (probeSqlServer("unix", socket, timeout).match(ProbeReachable(_)))
			return socket;
		if (port > 0) {
			final tcpAddr = NetPkg.joinHostPort(host, Std.string(port));
			if (probeSqlServer("tcp", tcpAddr, timeout).match(ProbeReachable(_))) {
				if (debugLog != null)
					debugLog('dolt: socket ${socket} unreachable, falling back to TCP ${tcpAddr}\n');
				return "";
			}
		}
		return socket;
	}
}
