package beadshx.config;

import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fmt.FmtPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.yaml.YamlPkg;
import go.NativeAnyMap;
import go.NativePointer;

/**
	Upstream config.GetStringFromDir (internal/config/config.go:693-727): one
	value of a workspace's own config.yaml.

	Why: workspace discovery reads `issue-prefix`, else `issue_prefix`, from
	the workspace's own config.yaml, without the layered configuration.
	Upstream decodes the file with yaml.v3 into a `map[string]interface{}` and
	prints a value that is not a string with fmt's `%v`, so `0x1F` reads `31`,
	`~` reads `<nil>` and a date reads as a time.
	What: that string, or "" when the file cannot be read or decoded, or
	lacks the key. A dotted key such as `dolt.auto-start` names a value in
	nested mappings; a part before the last that is absent or not a mapping
	also gives "".
	How: yaml.v3 decodes the file into a native `map[string]any`, as
	upstream's Unmarshal does. The typed native reads follow upstream's
	comma-ok index and type assertions: `asMap` for each part before the
	last, then `exists`, then `asString`, else fmt.Sprint for any other value.
**/
@:goNative
final class DirectoryConfigValue {
	public static function read(beadsDir:String, key:String):String {
		final content = OsPkg.readFile(FilepathPkg.join(beadsDir, "config.yaml"));
		if (content.value2 != null)
			return "";
		final root = NativePointer.of((null : NativeAnyMap));
		if (YamlPkg.unmarshal(content.value1, root) != null)
			return "";
		// Upstream splits off one part at a time with strings.SplitN(key, ".", 2); the parts are the same.
		final parts = key.split(".");
		var node = root.get();
		for (index in 0...parts.length - 1) {
			final nested = node.get(parts[index]).asMap();
			if (nested == null)
				return "";
			node = nested;
		}
		final last = parts[parts.length - 1];
		if (!node.exists(last))
			return "";
		final value = node.get(last);
		final text = value.asString();
		return text != null ? text : FmtPkg.sprint(value);
	}
}
