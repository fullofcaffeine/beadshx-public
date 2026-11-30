package beadshx.workspace;

import beadshx.config.ConfigProbes;
import beadshx.config.ConfigShow.readLegacyConfigFields;
import beadshx.config.ConfigShow.readMetadataFields;
import beadshx.config.LayeredConfig;

/** A workspace's metadata.json, or its legacy config.json, as upstream configfile.LoadForDiscovery reads it. */
enum ConfigFileRead {
	/** Neither file exists: upstream's nil config. */
	ConfigFileAbsent;

	/** The decoded configfile.Config fields by JSON tag (see ConfigShow.METADATA_CONFIG). */
	ConfigFileFields(fields:Map<String, String>);

	/** The file cannot be read or decoded: upstream's error. */
	ConfigFileUnreadable;
}

/**
	Upstream configfile.LoadForDiscovery for one `.beads` directory:
	metadata.json, else the legacy config.json, decoded as json.Unmarshal
	decodes configfile.Config, without the rewrite to metadata.json that
	configfile.Load does.
**/
function readConfigFile(beadsDir:String):ConfigFileRead {
	return switch readMetadataFields(beadsDir) {
		case MetadataAbsent: ConfigFileAbsent;
		case MetadataFields(fields): ConfigFileFields(fields);
		case MetadataFieldsLegacyOnly:
			final legacy = readLegacyConfigFields(beadsDir);
			legacy == null ? ConfigFileUnreadable : ConfigFileFields(legacy);
		case MetadataFieldsUndecodable(_) | MetadataFieldsUnsupported: ConfigFileUnreadable;
	};
}

/**
	Upstream configfile.IsSupportedBackend of the `backend` field: empty or
	`dolt`. This build registers no extension backend.
**/
function supportedBackend(fields:Map<String, String>):Bool {
	final backend = field(fields, "backend");
	return backend == "" || backend == "dolt";
}

/**
	Upstream Config.GetBackend is Dolt: every `backend` value except the
	removed `postgres`, `mysql` and `sqlite`, which upstream keeps so that
	store selection can refuse them.
**/
function doltBackend(fields:Map<String, String>):Bool {
	return !["postgres", "mysql", "sqlite"].contains(field(fields, "backend"));
}

/**
	Upstream Config.IsDoltServerMode: false for a backend other than Dolt;
	else the environment, the hosts, dolt_mode and the dolt.mode setting of
	`config`, in upstream's order (LayeredConfig.doltServerMode).
**/
function doltServerMode(fields:Map<String, String>, config:LayeredConfig):Bool {
	return doltBackend(fields) && config.doltServerMode(field(fields, "dolt_mode"), field(fields, "dolt_server_host"));
}

/** Upstream Config.IsDoltProxiedServerMode: a Dolt backend whose dolt_mode is `proxied-server` in any letter case. */
function doltProxiedServerMode(fields:Map<String, String>):Bool {
	return doltBackend(fields) && field(fields, "dolt_mode").toLowerCase() == "proxied-server";
}

/** Upstream Config.DatabasePath: BEADS_DOLT_DATA_DIR or dolt_data_dir, an absolute `database`, or `.beads/dolt`. */
function databasePath(fields:Map<String, String>, beadsDir:String):String {
	return ConfigProbes.doltDirectory(beadsDir, fields);
}

private function field(fields:Map<String, String>, tag:String):String {
	final value = fields.get(tag);
	return value == null ? "" : value;
}
