package beadshx.config;

import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.fmt.FmtPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.yaml.YamlPkg;
import go.NativeAny;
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

	/**
		Upstream readYamlValueAtPath with yamlScalarString
		(internal/config/yaml_config.go:367-402): one value of the YAML file at
		`path`, which upstream reads for the user config.yaml alone.

		What: a key written whole, such as `metrics.disabled: true`, wins;
		otherwise each dotted part names a value in nested mappings. A string
		reads as it is, Go nil (`~` or an empty value) as "", and any other
		value as fmt's `%v` prints it. "" when the file cannot be read or
		decoded, or lacks the key.
		How: yaml.v3 decodes the file into a native `map[string]any`, as for
		`read`, and the walk follows upstream's comma-ok index and map type
		assertions.
	**/
	public static function readAtPath(path:String, key:String):String {
		final content = OsPkg.readFile(path);
		if (content.value2 != null)
			return "";
		final root = NativePointer.of((null : NativeAnyMap));
		if (YamlPkg.unmarshal(content.value1, root) != null)
			return "";
		var node = root.get();
		if (node.exists(key))
			return scalarText(node.get(key));
		final parts = key.split(".");
		for (index in 0...parts.length) {
			if (!node.exists(parts[index]))
				return "";
			final value = node.get(parts[index]);
			if (index == parts.length - 1)
				return scalarText(value);
			final nested = value.asMap();
			if (nested == null)
				return "";
			node = nested;
		}
		return "";
	}

	/** Upstream yamlScalarString: a string as it is, Go nil as "", any other value as fmt's `%v`. */
	static function scalarText(value:NativeAny):String {
		final text = value.asString();
		if (text != null)
			return text;
		// Of the values that yaml.v3 decodes, only Go nil prints as `<nil>`, and a string never gets here.
		final printed = FmtPkg.sprint(value);
		return printed == "<nil>" ? "" : printed;
	}
}
