package beadshx.store;

import haxe.io.Path;

/** Result of parsing the `schema=` key from an existing workspace `.beads-toolchain` file. */
enum ToolchainSchemaPinParse {
	/** An existing `.beads-toolchain` file did not declare a `schema=` pin (must fail closed). */
	PinMissing;

	/** The file declared a valid positive integer schema pin (`schema=<version>`). */
	PinVersion(version:Int);

	/** The file declared invalid syntax, unsupported `format=`, or conflicting `schema=` entries. */
	PinMalformed(reason:String);
}

/** Pure, target-neutral outcome of evaluating an existing `.beads-toolchain` against a binary schema version. */
enum ToolchainPinCheckOutcome {
	/** Pin matches `binaryVersion`. */
	PinAllowed;

	/** Pin mismatched, and explicit owner override (`BD_ALLOW_SCHEMA_PIN_OVERRIDE=1`) was set. */
	PinAllowedWithWarning(warning:String);

	/** Pin mismatched without explicit owner override: MUST fail closed before opening Dolt. */
	PinMismatch(pinnedVersion:Int, binaryVersion:Int, pinLabel:String);

	/** Pin file was unreadable, missing `schema=`, unsupported `format=`, or malformed: MUST fail closed. */
	PinInvalid(reason:String, pinLabel:String);
}

/**
	Pure target-neutral rules for `.beads-toolchain` `schema=<N>` pin validation
	(BHX-M12-11 / `beadshx-m12.1`).

	Why: opening an embedded Dolt database pinned to an older schema (such as
	`schema=53`) with a newer binary (`v65`) risks silent schema auto-migration
	or incompatibility. Checking `.beads-toolchain` before calling the Dolt
	driver fails closed with zero bytes touched in `<beadsDir>/embeddeddolt`.

	What: 100% pure target-neutral Haxe (zero `go.*` and zero `sys.*` imports)
	so both `bdhx` and Node-hosted Caf (`TaskPort`) can share the exact same
	`.beads-toolchain` parser and fail-closed evaluator. Host filesystem/env
	probes live in `SchemaSkew.checkToolchainPinBeforeOpen`.
**/
final class ToolchainSchemaPin {
	public static inline final PIN_FILENAME = ".beads-toolchain";
	public static inline final OVERRIDE_ENV = "BD_ALLOW_SCHEMA_PIN_OVERRIDE";

	/**
		Parses an existing `.beads-toolchain` file in `key=value` format.
		Blank lines and `#`-prefixed comments are ignored.
		Any non-comment line without a valid `key=value` pair, any `format=`
		other than `1`, any malformed `schema=` value, or conflicting duplicate
		`schema=` entries fail closed with `PinMalformed`.
	**/
	public static function parseToolchainSchemaPin(text:String):ToolchainSchemaPinParse {
		final normalized = StringTools.replace(text, "\r\n", "\n");
		final lines = StringTools.replace(normalized, "\r", "\n").split("\n");
		var foundVersion:Null<Int> = null;
		var foundFormat:Null<String> = null;
		for (rawLine in lines) {
			final line = StringTools.trim(rawLine);
			if (line == "" || StringTools.startsWith(line, "#"))
				continue;
			final eq = line.indexOf("=");
			if (eq <= 0)
				return PinMalformed('malformed line in ${PIN_FILENAME} (expected key=value)');
			final key = StringTools.trim(line.substr(0, eq));
			if (!~/^[a-zA-Z0-9._-]+$/.match(key))
				return PinMalformed('invalid key "${key}" in ${PIN_FILENAME}');
			final rawValue = StringTools.trim(line.substr(eq + 1));
			if (key == "format") {
				if (rawValue != "1")
					return PinMalformed('unsupported format=${rawValue} in ${PIN_FILENAME} (expected format=1)');
				if (foundFormat != null && foundFormat != rawValue)
					return PinMalformed('conflicting format= entries in ${PIN_FILENAME}');
				foundFormat = rawValue;
				continue;
			}
			if (key != "schema")
				continue;
			if (rawValue == "")
				return PinMalformed('empty schema= value in ${PIN_FILENAME}');
			if (!~/^[1-9][0-9]{0,8}$/.match(rawValue))
				return PinMalformed('invalid schema=${rawValue} in ${PIN_FILENAME} (expected a positive integer)');
			final parsed = Std.parseInt(rawValue);
			if (parsed == null || parsed <= 0)
				return PinMalformed('invalid schema=${rawValue} in ${PIN_FILENAME}');
			if (foundVersion != null && foundVersion != parsed)
				return PinMalformed('conflicting schema= entries (${foundVersion} vs ${parsed}) in ${PIN_FILENAME}');
			foundVersion = parsed;
		}
		return foundVersion == null ? PinMissing : PinVersion(foundVersion);
	}

	/**
		Evaluates a parsed existing `.beads-toolchain` pin against `binaryVersion`.
		An existing `.beads-toolchain` file MUST declare a valid `schema=<N>` pin
		(`PinMissing` fails closed as `PinInvalid`).
		Note: `BD_IGNORE_SCHEMA_SKEW=1` does NOT override `.beads-toolchain`;
		only an explicit `allowOverride` (`BD_ALLOW_SCHEMA_PIN_OVERRIDE=1`) permits
		proceeding across a pin mismatch. Malformed or missing-schema files always
		fail closed even when `allowOverride` is true.
	**/
	public static function evaluateToolchainSchemaPin(parsed:ToolchainSchemaPinParse, binaryVersion:Int, allowOverride:Bool,
			pinLabel:String):ToolchainPinCheckOutcome {
		return switch parsed {
			case PinMissing:
				PinInvalid('missing required schema= entry in ${pinLabel}', pinLabel);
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

	/**
		Computes the candidate `<workspace-root>/.beads-toolchain` path for a
		`.beads` directory path without touching the filesystem.
		Handles single-segment relative paths such as `".beads"` or `".beads/"`
		by resolving parent `"."` -> `".beads-toolchain"`.
	**/
	public static function pinFileCandidateForBeadsDir(beadsDir:String):Null<String> {
		if (beadsDir == null)
			return null;
		final trimmed = StringTools.trim(beadsDir);
		if (trimmed == "")
			return null;
		final cleaned = Path.removeTrailingSlashes(trimmed);
		if (cleaned == "" || cleaned == "/" || cleaned == "\\")
			return null;
		final parent = Path.directory(cleaned);
		if (parent == cleaned)
			return null;
		final workspaceRoot = parent == "" ? "." : parent;
		return Path.join([workspaceRoot, PIN_FILENAME]);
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
}
