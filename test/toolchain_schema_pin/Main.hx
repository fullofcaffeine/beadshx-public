import beadshx.store.ToolchainSchemaPin;
import beadshx.store.ToolchainSchemaPin.ToolchainPinCheckOutcome;
import beadshx.store.ToolchainSchemaPin.ToolchainSchemaPinParse;
import haxe.io.Path;
import sys.FileSystem;
import sys.io.File;

class Main {
	static function fail(message:String):Void {
		throw message;
	}

	static function assertTrue(condition:Bool, message:String):Void {
		if (!condition)
			fail(message);
	}

	static function main():Void {
		// 1. Pure parser tests.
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
		switch ToolchainSchemaPin.parseToolchainSchemaPin("schema=\n") {
			case PinMalformed(_):
			case other:
				fail('expected PinMalformed for empty schema=, got $other');
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("schema=0\n") {
			case PinMalformed(_):
			case other:
				fail('expected PinMalformed for schema=0, got $other');
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("schema=v53\n") {
			case PinMalformed(_):
			case other:
				fail('expected PinMalformed for schema=v53, got $other');
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("schema=53\nschema=65\n") {
			case PinMalformed(_):
			case other:
				fail('expected PinMalformed for conflicting duplicate schema=, got $other');
		}
		switch ToolchainSchemaPin.parseToolchainSchemaPin("schema=53\nschema=53\n") {
			case PinVersion(53):
			case other:
				fail('expected PinVersion(53) for matching duplicate schema=, got $other');
		}

		// 2. Pure evaluator tests (target-neutral, zero Go imports).
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinMissing, 65, false, ".beads-toolchain") {
			case PinAllowed:
			case other:
				fail('PinMissing expected PinAllowed, got $other');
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

		// Explicit owner override allows open and returns warning text.
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinVersion(53), 65, true, ".beads-toolchain") {
			case PinAllowedWithWarning(warning):
				assertTrue(warning.indexOf("schema=53") >= 0, 'expected override warning, got $warning');
			case other:
				fail('expected PinAllowedWithWarning, got $other');
		}

		// Malformed pin fails closed EVEN when allowOverride is true.
		switch ToolchainSchemaPin.evaluateToolchainSchemaPin(PinMalformed("bad"), 65, true, ".beads-toolchain") {
			case PinInvalid("bad", ".beads-toolchain"):
				final msg = ToolchainSchemaPin.formatPinInvalidMessage("bad");
				assertTrue(msg.indexOf("invalid .beads-toolchain") >= 0, 'invalid text missing prefix: $msg');
			case other:
				fail('expected PinInvalid even under override, got $other');
		}

		// 3. Filesystem integration test in disposable temp directory.
		final tmpBase = Sys.getEnv("TMPDIR") != null && Sys.getEnv("TMPDIR") != "" ? Sys.getEnv("TMPDIR") : "/tmp";
		final root = Path.join([tmpBase, 'beadshx-pin-unit-${Std.int(haxe.Timer.stamp() * 1000000)}']);
		final beadsDir = Path.join([root, ".beads"]);
		FileSystem.createDirectory(root);
		FileSystem.createDirectory(beadsDir);
		try {
			// Absent .beads-toolchain -> allowed.
			switch ToolchainSchemaPin.checkToolchainSchemaPin(beadsDir, 65) {
				case PinAllowed:
				case other:
					fail('missing pin file expected PinAllowed, got $other');
			}

			// Present schema=53 -> fails closed EVEN if BD_IGNORE_SCHEMA_SKEW=1.
			File.saveContent(Path.join([root, ".beads-toolchain"]), "format=1\nschema=53\n");
			Sys.putEnv("BD_IGNORE_SCHEMA_SKEW", "1");
			Sys.putEnv("BD_ALLOW_SCHEMA_PIN_OVERRIDE", "");
			switch ToolchainSchemaPin.checkToolchainSchemaPin(beadsDir, 65) {
				case PinMismatch(53, 65, ".beads-toolchain"):
				case other:
					fail('expected fail-closed mismatch under BD_IGNORE_SCHEMA_SKEW=1, got $other');
			}

			// Present schema=65 -> allowed.
			File.saveContent(Path.join([root, ".beads-toolchain"]), "format=1\nschema=65\n");
			switch ToolchainSchemaPin.checkToolchainSchemaPin(beadsDir, 65) {
				case PinAllowed:
				case other:
					fail('matching pin file expected PinAllowed, got $other');
			}
		} catch (e:haxe.Exception) {
			cleanup(root);
			throw e;
		}
		cleanup(root);
		Sys.println("toolchain schema pin Haxe contracts: PASS");
	}

	static function cleanup(dir:String):Void {
		if (!FileSystem.exists(dir))
			return;
		for (entry in FileSystem.readDirectory(dir)) {
			final full = Path.join([dir, entry]);
			if (FileSystem.isDirectory(full))
				cleanup(full);
			else
				FileSystem.deleteFile(full);
		}
		FileSystem.deleteDirectory(dir);
	}
}
