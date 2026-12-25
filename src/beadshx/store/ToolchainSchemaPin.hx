package beadshx.store;

import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

/** Result of parsing the `schema=` key from a workspace `.beads-toolchain` file. */
enum ToolchainSchemaPinParse {
	/** The file did not declare a `schema=` pin. */
	PinMissing;

	/** The file declared a valid positive integer schema pin (`schema=<version>`). */
	PinVersion(version:Int);

	/** The file declared an invalid or conflicting `schema=` entry and must fail closed. */
	PinMalformed(reason:String);
}

/** Pure, target-neutral outcome of evaluating `.beads-toolchain` against a binary schema version. */
enum ToolchainPinCheckOutcome {
	/** No pin file, no `schema=` entry, or the pin matches `binaryVersion`. */
	PinAllowed;

	/** Pin mismatched, but explicit owner override (`BD_ALLOW_SCHEMA_PIN_OVERRIDE=1`) was set. */
	PinAllowedWithWarning(warning:String);

	/** Pin mismatched without explicit owner override: MUST fail closed before opening Dolt. */
	PinMismatch(pinnedVersion:Int, binaryVersion:Int, pinLabel:String);

	/** Pin file was unreadable or malformed: MUST fail closed even if override is set. */
	PinInvalid(reason:String, pinLabel:String);
}

/**
	Reads and enforces the optional workspace `.beads-toolchain` `schema=<N>` pin
	BEFORE any embedded Dolt handle is opened (BHX-M12-11 / `beadshx-m12.1`).

	Why: opening an embedded Dolt database pinned to an older schema (such as
	`schema=53`) with a newer binary (`v65`) risks silent schema auto-migration
	or incompatibility. Checking `.beads-toolchain` before calling the Dolt
	driver fails closed with zero bytes touched in `<beadsDir>/embeddeddolt`.

	What: 100% target-neutral Haxe (zero Go imports) so both `bdhx` and
	Node-hosted Caf (`TaskPort`) can share the exact same `.beads-toolchain` rules.
**/
final class ToolchainSchemaPin {
	public static inline final PIN_FILENAME = ".beads-toolchain";
	public static inline final OVERRIDE_ENV = "BD_ALLOW_SCHEMA_PIN_OVERRIDE";

	/**
		Parses `schema=<positive-int>` from `.beads-toolchain` text.
		Blank lines and `#`-prefixed comments are ignored.
		Malformed or conflicting duplicate `schema=` entries fail closed.
	**/
	public static function parseToolchainSchemaPin(text:String):ToolchainSchemaPinParse {
		final normalized = StringTools.replace(text, "\r\n", "\n");
		final lines = StringTools.replace(normalized, "\r", "\n").split("\n");
		var foundVersion:Null<Int> = null;
		for (rawLine in lines) {
			final line = StringTools.trim(rawLine);
			if (line == "" || StringTools.startsWith(line, "#"))
				continue;
			final eq = line.indexOf("=");
			if (eq < 0)
				continue;
			final key = StringTools.trim(line.substr(0, eq));
			if (key != "schema")
				continue;
			final rawValue = StringTools.trim(line.substr(eq + 1));
			if (rawValue == "")
				return PinMalformed("empty schema= value in .beads-toolchain");
			if (!~/^[1-9][0-9]{0,8}$/.match(rawValue))
				return PinMalformed('invalid schema=${rawValue} in .beads-toolchain (expected a positive integer)');
			final parsed = Std.parseInt(rawValue);
			if (parsed == null || parsed <= 0)
				return PinMalformed('invalid schema=${rawValue} in .beads-toolchain');
			if (foundVersion != null && foundVersion != parsed)
				return PinMalformed('conflicting schema= entries (${foundVersion} vs ${parsed}) in .beads-toolchain');
			foundVersion = parsed;
		}
		return foundVersion == null ? PinMissing : PinVersion(foundVersion);
	}

	/**
		Evaluates a parsed `.beads-toolchain` pin against `binaryVersion`.
		Note: `BD_IGNORE_SCHEMA_SKEW=1` does NOT override `.beads-toolchain`;
		only an explicit `allowOverride` (`BD_ALLOW_SCHEMA_PIN_OVERRIDE=1`) permits
		proceeding across a pin mismatch. Malformed pins always fail closed.
	**/
	public static function evaluateToolchainSchemaPin(parsed:ToolchainSchemaPinParse, binaryVersion:Int, allowOverride:Bool,
			pinLabel:String):ToolchainPinCheckOutcome {
		return switch parsed {
			case PinMissing:
				PinAllowed;
			case PinMalformed(reason):
				PinInvalid(reason, pinLabel);
			case PinVersion(pinned) if (pinned == binaryVersion):
				PinAllowed;
			case PinVersion(pinned):
				if (allowOverride) {
					return
						PinAllowedWithWarning('Warning: toolchain schema pin override active — .beads-toolchain pins schema=${pinned}, binary expects v${binaryVersion}\n');
				}
				PinMismatch(pinned, binaryVersion, pinLabel);
		};
	}

	/** Formats the fail-closed mismatch diagnostic text without leaking machine-local paths. */
	public static function formatPinMismatchMessage(pinnedVersion:Int, binaryVersion:Int):String {
		return 'toolchain schema pin mismatch: .beads-toolchain pins schema=${pinnedVersion}, binary expects v${binaryVersion} '
			+ '(refusing to open or migrate embeddeddolt; use the pinned bd client or set BD_ALLOW_SCHEMA_PIN_OVERRIDE=1 for an explicit owner migration)';
	}

	/** Formats the fail-closed invalid-pin diagnostic text. */
	public static function formatPinInvalidMessage(error:String):String {
		return 'invalid .beads-toolchain: ${error}';
	}

	/** Whether the explicit owner migration override environment variable is set to `1`. */
	public static function allowsSchemaPinOverride():Bool {
		return Sys.getEnv(OVERRIDE_ENV) == "1";
	}

	/**
		Resolves `<workspace-root>/.beads-toolchain` from `beadsDir` (typically
		`<workspace-root>/.beads`). Returns `null` when no pin file exists.
	**/
	public static function resolvePinPathForBeadsDir(beadsDir:String):Null<String> {
		if (beadsDir == null || StringTools.trim(beadsDir) == "")
			return null;
		final cleaned = Path.removeTrailingSlashes(beadsDir);
		final parent = Path.directory(cleaned);
		if (parent == "" || parent == cleaned)
			return null;
		final candidate = Path.join([parent, PIN_FILENAME]);
		return try {
			if (FileSystem.exists(candidate) && !FileSystem.isDirectory(candidate))
				candidate
			else
				null;
		} catch (_:haxe.Exception) {
			null;
		};
	}

	/**
		Checks the optional `.beads-toolchain` pin adjacent to `beadsDir` BEFORE
		opening any embedded Dolt handle.
	**/
	public static function checkToolchainSchemaPin(beadsDir:String, binaryVersion:Int):ToolchainPinCheckOutcome {
		final pinPath = resolvePinPathForBeadsDir(beadsDir);
		if (pinPath == null)
			return PinAllowed;
		final text = try {
			File.getContent(pinPath);
		} catch (e:haxe.Exception) {
			return PinInvalid('could not read ${PIN_FILENAME}: ${e.message}', PIN_FILENAME);
		};
		return evaluateToolchainSchemaPin(parseToolchainSchemaPin(text), binaryVersion, allowsSchemaPinOverride(), PIN_FILENAME);
	}
}
