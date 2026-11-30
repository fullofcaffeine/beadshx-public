package beadshx.config;

import beadshx.nativeextern.bytes.Buffer;
import beadshx.nativeextern.filepath.FilepathPkg;
import beadshx.nativeextern.os.OsPkg;
import beadshx.nativeextern.strconv.StrconvPkg;
import beadshx.nativeextern.template.TemplatePkg;
import beadshx.nativeextern.yaml.YamlPkg;
import go.NativeAnyMap;

/**
	Upstream config.GetStringFromDir (internal/config/config.go:693-727) for a
	top-level key of one workspace's config.yaml.

	Why: workspace discovery reads `issue-prefix`, else `issue_prefix`, from
	the workspace's own config.yaml, without the layered configuration.
	Upstream decodes the file with yaml.v3 into a `map[string]interface{}` and
	prints a value that is not a string with fmt's `%v`, so `0x1F` reads `31`,
	`~` reads `<nil>` and a date reads as a time.
	What: that string, or "" when the file cannot be read or decoded, or
	lacks the key. The key must not contain a dot: upstream reads a dotted key
	from nested mappings, which no caller here needs.
	How: yaml.v3 decodes the file into a native `map[string]any`, as
	upstream's Unmarshal does. Haxe cannot read a Go `any` back, so
	text/template, which ranges over a map in key order and whose `print`
	is fmt.Sprint, finds the key and prints its value: for one operand that
	is a string's own text and any other value's `%v`.
**/
@:goNative
final class DirectoryConfigValue {
	public static function read(beadsDir:String, key:String):String {
		final content = OsPkg.readFile(FilepathPkg.join(beadsDir, "config.yaml"));
		if (content.value2 != null)
			return "";
		final root = new NativeAnyMap();
		if (YamlPkg.unmarshal(content.value1, root) != null)
			return "";
		final lookup = TemplatePkg.create("config")
			.parse("{{range $key, $value := .}}{{if eq $key " + StrconvPkg.quote(key) + "}}{{print $value}}{{end}}{{end}}");
		if (lookup.value2 != null)
			return "";
		final output = new Buffer();
		return lookup.value1.execute(output, root) == null ? output.stringValue() : "";
	}
}
