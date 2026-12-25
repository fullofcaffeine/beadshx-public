import beadshx.store.ToolchainSchemaPin;
import beadshx.store.ToolchainSchemaPin.ToolchainPinCheckOutcome;
import beadshx.store.ToolchainSchemaPin.ToolchainSchemaPinParse;

class Main {
	static function fail(message:String):Void {
		throw message;
	}

	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			fail(message);
	}

	static function main():Void {
		// 1. Pure parser tests (zero sys.* or go.* imports).
		switch ToolchainSchemaPin.parseToolchainSchemaPin("format=1\nclient=stock-1.1.2\nschema=53\nsha256=abc\n") {
			case PinVersion(53):
			case other:
				fail('expected PinVersion(53), got $other');
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("# comment\n\r\n  schema = 65  \r\n") {
			case PinVersion(65):
			case other:
				fail('expected PinVersion(65), got $other');
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("format=1\nclient=bdhx\n") {
			case PinMissing:
			case other:
				fail('expected PinMissing, got $other');
		}
		// Corrupt non-key=value lines, YAML, JSON, conflict markers, empty key, unsupported format=2 must fail closed.
		for (corrupt in [
			"schema: 53\n",
			"{\"schema\": 53}\n",
			"<<<<<<< HEAD\nschema=53\n",
			"schema\n",
			"=53\n",
			"bad key=53\n",
			"format=2\nschema=65\n",
			"format=\nschema=65\n",
			"schema=\n",
			"schema=0\n",
			"schema=v53\n",
			"schema=53\nschema=65\n"
		]) {
			switch ToolchainSchemaPin.parseToolchainSchemaPin(corrupt) {
				case PinMalformed(_):
				case other:
					fail('expected PinMalformed for "$corrupt", got $other');
			}
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("schema=53\nschema=53\n") {
			case PinVersion(53):
			case other:
				fail('expected PinVersion(53) for matching duplicate schema=, got $other');
		}

		// 2. Pure candidate-path derivation (including single-segment relative ".beads").
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir(".beads") == ".beads-toolchain",
			'relative .beads candidate: ${ToolchainSchemaPin.pinFileCandidateForBeadsDir(".beads")}');
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir(".beads/") == ".beads-toolchain",
			'relative .beads/ candidate: ${ToolchainSchemaPin.pinFileCandidateForBeadsDir(".beads/")}');
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir("./.beads") == ".beads-toolchain",
			'dot-relative ./.beads candidate: ${ToolchainSchemaPin.pinFileCandidateForBeadsDir("./.beads")}');
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir("sub/.beads") == "sub/.beads-toolchain",
			'nested relative sub/.beads candidate: ${ToolchainSchemaPin.pinFileCandidateForBeadsDir("sub/.beads")}');
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir("/repo/.beads") == "/repo/.beads-toolchain",
			'absolute .beads candidate: ${ToolchainSchemaPin.pinFileCandidateForBeadsDir("/repo/.beads")}');
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir("") == null, "empty path -> null");
		assertTrue(ToolchainSchemaPin.pinFileCandidateForBeadsDir("/") == null, "root path -> null");

		// 3. Pure evaluator tests (existing file missing schema= fails closed even under override).
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinMissing, 65, true, ".beads-toolchain") {
			case PinInvalid(reason, ".beads-toolchain"):
				assertTrue(reason.indexOf("missing required schema=") >= 0, 'missing schema reason: $reason');
			case other:
				fail('PinMissing on existing file expected PinInvalid, got $other');
		}
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinVersion(65), 65, false, ".beads-toolchain") {
			case PinAllowed:
			case other:
				fail('matching pin expected PinAllowed, got $other');
		}
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinVersion(53), 65, false, ".beads-toolchain") {
			case PinMismatch(53, 65, ".beads-toolchain"):
				final msg = ToolchainSchemaPin.formatPinMismatchMessage(53, 65);
				assertTrue(msg.indexOf("schema=53") >= 0, 'mismatch text missing schema=53: $msg');
				assertTrue(msg.indexOf("v65") >= 0, 'mismatch text missing v65: $msg');
				assertTrue(msg.indexOf("BD_ALLOW_SCHEMA_PIN_OVERRIDE=1") >= 0, 'mismatch text missing override hint: $msg');
			case other:
				fail('expected PinMismatch(53, 65), got $other');
		}
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinVersion(53), 65, true, ".beads-toolchain") {
			case PinAllowedWithWarning(warning):
				assertTrue(warning.indexOf("schema=53") >= 0, 'expected override warning, got $warning');
			case other:
				fail('expected PinAllowedWithWarning, got $other');
		}
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinMalformed("bad"), 65, true, ".beads-toolchain") {
			case PinInvalid("bad", ".beads-toolchain"):
				final msg = ToolchainSchemaPin.formatPinInvalidMessage("bad");
				assertTrue(msg.indexOf("invalid .beads-toolchain") >= 0, 'invalid text missing prefix: $msg');
			case other:
				fail('expected PinInvalid even under override, got $other');
		}

		trace("toolchain schema pin Haxe contracts: PASS");
	}
}
