package beadshx.store;

#if (go || go_output)
import beadshx.store.uow.ProxiedWriteSession;
import beadshx.store.uow.ServerWriteSession;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.RetryPolicy;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkResult;
#end

/**
	Active storage write transport selected for a workspace.

	Why: unifying embedded, direct-server, and proxied-server write routing
	under one explicit enum avoids scattering mode booleans across commands and
	never requires adding any method to `EmbeddedWritePort`.
**/
enum WriteTransportMode {
	/** In-process embedded Dolt engine (`EmbeddedWriteAccess.runTx`). */
	TransportEmbedded;

	/** Direct TCP/Unix-socket `dolt sql-server` (`ServerWriteSession`). */
	TransportDirectServer;

	/** Authenticated `db-proxy` fronting a managed or external Dolt server (`ProxiedWriteSession`). */
	TransportProxiedServer;
}

/**
	Mode classifier and CGO-free write transport dispatcher across `embedded`,
	`direct-server`, and `proxied-server` topologies.

	Why: `EmbeddedWritePort` stays frozen for embedded CGO writes while
	`ServerWriteSession` and `ProxiedWriteSession` provide CGO-free MySQL
	unit-of-work transport in both `portable-nocgo` and `release-cgo` builds.
**/
final class WriteTransportAccess {
	/** Strict read-only refusal shared across write transports. */
	public static inline final ERR_READ_ONLY = "database is read-only";

	/**
		Classifies which write transport a resolved workspace uses.

		Proxied mode takes precedence over direct-server mode when both flags
		are set, matching upstream `cmd/bd/main.go` dispatch order.

		@param opensServerStore Whether the workspace opens a Dolt SQL server store.
		@param proxiedServer Whether the workspace is configured for `proxied-server` mode.
		@return Selected `WriteTransportMode`.
	**/
	public static function classifyMode(opensServerStore:Bool, proxiedServer:Bool):WriteTransportMode {
		if (proxiedServer)
			return TransportProxiedServer;
		if (opensServerStore)
			return TransportDirectServer;
		return TransportEmbedded;
	}

	/**
		Returns the stable human/log label for `mode` (`"embedded"`,
		`"direct-server"`, or `"proxied-server"`).

		@param mode Classified write transport mode.
		@return Stable lowercase mode label.
	**/
	public static function modeLabel(mode:WriteTransportMode):String {
		return switch mode {
			case TransportEmbedded: "embedded";
			case TransportDirectServer: "direct-server";
			case TransportProxiedServer: "proxied-server";
		};
	}

	/**
		Reports whether `mode` uses a Dolt SQL server (direct or proxied) rather
		than the in-process embedded engine.

		@param mode Classified write transport mode.
		@return `true` for direct-server and proxied-server modes.
	**/
	public static function usesSqlServer(mode:WriteTransportMode):Bool {
		return switch mode {
			case TransportEmbedded: false;
			case TransportDirectServer | TransportProxiedServer: true;
		};
	}

	#if (go || go_output)
	/**
		Executes `body` inside one unit-of-work transaction routed by `mode`:
		- `TransportEmbedded`: delegates to `EmbeddedWriteAccess.runTx` (zero new
		  `EmbeddedWritePort` methods!).
		- `TransportDirectServer`: runs via CGO-free `ServerWriteSession.run`.
		- `TransportProxiedServer`: runs via CGO-free `ProxiedWriteSession.run`.

		@param mode Selected storage transport mode.
		@param beadsDir Resolved `.beads` workspace directory.
		@param databaseName Target Dolt database name.
		@param body Confined transaction callback.
		@param readOnly When true, refuses before opening any writable connection.
		@param commitAuthor Optional embedded commit author override.
		@param retryPolicy Optional server/proxied serialization retry policy.
		@return Typed result value or error message.
	**/
	public static function runTx<T>(mode:WriteTransportMode, beadsDir:String, databaseName:String, body:UnitOfWorkTx->UnitOfWorkBodyOutcome<T>,
			readOnly:Bool = false, ?commitAuthor:String, ?retryPolicy:RetryPolicy):StoreResult<T> {
		if (readOnly)
			return Failure(ERR_READ_ONLY);

		return switch mode {
			case TransportEmbedded:
				EmbeddedWriteAccess.runTx(beadsDir, databaseName, body, commitAuthor);

			case TransportDirectServer:
				unwrapUnitOfWorkResult(ServerWriteSession.run({
					beadsDir: beadsDir,
					selectedDatabase: databaseName,
					readOnly: false,
					retryPolicy: retryPolicy
				}, body));

			case TransportProxiedServer:
				unwrapUnitOfWorkResult(ProxiedWriteSession.run({
					beadsDir: beadsDir,
					databaseOverride: databaseName,
					readOnly: false,
					retryPolicy: retryPolicy
				}, body));
		};
	}

	static function unwrapUnitOfWorkResult<T>(outcome:UnitOfWorkResult<T>):StoreResult<T> {
		return switch outcome {
			case UoWCommitted(value, _, _):
				Success(value);
			case UoWFailed(failure):
				Failure(failure.formattedMessage());
		};
	}
	#end
}
