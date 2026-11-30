package beadshx.nativeextern.yaml;

/**
	gopkg.in/yaml.v3's decoder, which upstream config.GetStringFromDir reads
	a workspace's config.yaml with (internal/config/config.go:693-727).
**/
@:go.import("gopkg.in/yaml.v3")
@:go.package("yaml")
@:goNative
extern class YamlPkg {
	/**
		`yaml.Unmarshal(data, out)`: decodes the first document of `data` into
		`out`. A `go.NativeAnyMap` receives a mapping as Go code's
		`map[string]interface{}` does: each key as a string, nested string-keyed
		mappings as the same map type, and each scalar as yaml.v3 resolves it.
		Null on success; else the parse or type error, after the decoder has
		stored what it could.
	**/
	@:go.name("Unmarshal") public static function unmarshal(data:go.NativeSlice<go.NativeByte>, out:go.NativeAny):Null<go.NativeError>;
}
