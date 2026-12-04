package beadshx.domain;

import beadshx.domain.IssueFailure.IssueParse;
import haxe.io.Bytes;

/**
	The metadata of an issue: arbitrary JSON for extension points, such as
	tool annotations or file lists (upstream Issue.Metadata, a
	json.RawMessage, internal/types/types.go:108-111).

	Why: metadata is free-form JSON, but a free-form value must not become a
	Dynamic bag, and upstream checks it only on create, update and import.
	What: the exact JSON text; the empty text is no metadata. The store keeps
	any bytes, malformed JSON included (StoredMetadata), so `ofStored` keeps
	them too. How: `parse` checks a new value as the issue check does, with
	encoding/json.Valid; typed readers of its content stay with their
	consumers (StoredMetadata, JsonValue).
**/
abstract IssueMetadata(String) {
	private inline function new(value:String) {
		this = value;
	}

	/** Upstream's metadata check (internal/types/types.go:400-405): empty, or one valid JSON value. */
	public static function parse(raw:String):IssueParse<IssueMetadata> {
		return raw == "" || isGoJsonValid(raw) ? Valid(new IssueMetadata(raw)) : Invalid(MetadataMalformed);
	}

	/** Metadata that the store returned, with its exact bytes. */
	public static inline function ofStored(raw:String):IssueMetadata {
		return new IssueMetadata(raw);
	}

	/** Whether the issue has no metadata: upstream's `len(Metadata) == 0`. */
	public inline function isAbsent():Bool {
		return this == "";
	}

	/** Whether the text is one valid JSON value, as encoding/json.Valid decides. */
	public function isValidJson():Bool {
		return isGoJsonValid(this);
	}

	public inline function toString():String {
		return this;
	}
}

/**
	A key of issue metadata, as a query or a filter names it, such as
	`jira.sprint` or `jira/sprint`.
**/
abstract MetadataKey(String) {
	private inline function new(value:String) {
		this = value;
	}

	/**
		Upstream ValidateMetadataKey (internal/storage/metadata.go:208-221): a
		letter or `_`, then letters, digits, `_`, `.` or `/`, all ASCII, so that
		the key is safe in a JSON path.
	**/
	public static function parse(raw:String):IssueParse<MetadataKey> {
		if (raw == "")
			return Invalid(MetadataKeyMalformed(raw));
		for (index in 0...raw.length) {
			final code = raw.charCodeAt(index);
			final letter = code >= "a".code && code <= "z".code || code >= "A".code && code <= "Z".code || code == "_".code;
			if (!letter && (index == 0 || !(code >= "0".code && code <= "9".code || code == ".".code || code == "/".code)))
				return Invalid(MetadataKeyMalformed(raw));
		}
		return Valid(new MetadataKey(raw));
	}

	public inline function toString():String {
		return this;
	}
}

/** The kind of an open JSON container. */
private enum JsonContainer {
	JsonArray;
	JsonObject;
}

/** What Go's JSON scanner (encoding/json/scanner.go) finds in a text. */
enum GoJsonScan {
	/** Exactly one JSON value, with only JSON whitespace around it. */
	GoJsonWellFormed;

	/** Any other syntax error, found before any container nests too deep. */
	GoJsonMalformed;

	/**
		A container that nests deeper than encoding/json allows. `opener` is the
		byte, `{` or `[`, that opens the first such container; Go reports
		`invalid character '<opener>' exceeded max depth`.
	**/
	GoJsonTooDeep(opener:Int);
}

/** Go's encoding/json.Valid: `scanGoJson` of the text on its own. */
private function isGoJsonValid(raw:String):Bool {
	return switch scanGoJson(raw, 0) {
		case GoJsonWellFormed: true;
		case GoJsonMalformed | GoJsonTooDeep(_): false;
	};
}

/**
	Go's JSON scanner over the UTF-8 bytes of `raw`. Go accepts exactly one
	JSON value, with only space, tab, line feed and carriage return around it.

	Why: encoding/json refuses nesting deeper than 10000 containers
	(scanner.go maxNestingDepth), both in json.Valid and when json.Encoder
	indents a document that holds a json.RawMessage, such as issue metadata.
	What: the first error in the text, as Go stops at it. `enclosingDepth`
	counts the containers that are already open around `raw` in its document;
	0 reads the text on its own, as json.Valid does. How: it follows Go's
	scanner and keeps the open containers on a stack instead of recursing, so
	a deep value cannot exhaust the call stack. Like Go, it accepts repeated
	object keys and does not check that a string is UTF-8.
**/
function scanGoJson(raw:String, enclosingDepth:Int):GoJsonScan {
	final bytes = Bytes.ofString(raw);
	final length = bytes.length;
	final open = new Array<JsonContainer>();
	var index = skipJsonSpace(bytes, 0);
	var expectValue = true;
	while (true) {
		if (expectValue) {
			if (index >= length)
				return GoJsonMalformed;
			switch bytes.get(index) {
				case "{".code | "[".code:
					final container = bytes.get(index) == "{".code ? JsonObject : JsonArray;
					open.push(container);
					// scanner.pushParseState: maxNestingDepth is 10000.
					if (enclosingDepth + open.length > 10000)
						return GoJsonTooDeep(bytes.get(index));
					index = skipJsonSpace(bytes, index + 1);
					final close = container == JsonObject ? "}".code : "]".code;
					if (index < length && bytes.get(index) == close) {
						open.pop();
						index++;
						expectValue = false;
					} else if (container == JsonObject) {
						index = scanJsonKey(bytes, index);
						if (index < 0)
							return GoJsonMalformed;
					}
				case '"'.code:
					index = scanJsonString(bytes, index);
					if (index < 0)
						return GoJsonMalformed;
					expectValue = false;
				case "t".code:
					index = scanJsonLiteral(bytes, index, "true");
					if (index < 0)
						return GoJsonMalformed;
					expectValue = false;
				case "f".code:
					index = scanJsonLiteral(bytes, index, "false");
					if (index < 0)
						return GoJsonMalformed;
					expectValue = false;
				case "n".code:
					index = scanJsonLiteral(bytes, index, "null");
					if (index < 0)
						return GoJsonMalformed;
					expectValue = false;
				case _:
					index = scanJsonNumber(bytes, index);
					if (index < 0)
						return GoJsonMalformed;
					expectValue = false;
			}
			continue;
		}
		index = skipJsonSpace(bytes, index);
		if (open.length == 0)
			return index == length ? GoJsonWellFormed : GoJsonMalformed;
		if (index >= length)
			return GoJsonMalformed;
		final container = open[open.length - 1];
		final code = bytes.get(index);
		if (code == ",".code) {
			index = skipJsonSpace(bytes, index + 1);
			if (container == JsonObject) {
				index = scanJsonKey(bytes, index);
				if (index < 0)
					return GoJsonMalformed;
			}
			expectValue = true;
		} else if (code == (container == JsonObject ? "}".code : "]".code)) {
			open.pop();
			index++;
		} else
			return GoJsonMalformed;
	}
}

/** An object key at `index`, then its colon: the index of the value after them, or -1. */
private function scanJsonKey(bytes:Bytes, index:Int):Int {
	if (index >= bytes.length || bytes.get(index) != '"'.code)
		return -1;
	var next = scanJsonString(bytes, index);
	if (next < 0)
		return -1;
	next = skipJsonSpace(bytes, next);
	if (next >= bytes.length || bytes.get(next) != ":".code)
		return -1;
	return skipJsonSpace(bytes, next + 1);
}

/** A string at `index`: the index after its closing quote, or -1. A control byte or an unknown escape fails. */
private function scanJsonString(bytes:Bytes, index:Int):Int {
	var next = index + 1;
	while (next < bytes.length) {
		final code = bytes.get(next);
		if (code == '"'.code)
			return next + 1;
		if (code < 0x20)
			return -1;
		if (code == "\\".code) {
			if (next + 1 >= bytes.length)
				return -1;
			switch bytes.get(next + 1) {
				case '"'.code | "\\".code | "/".code | "b".code | "f".code | "n".code | "r".code | "t".code:
					next += 2;
				case "u".code:
					for (offset in 2...6)
						if (next + offset >= bytes.length || !isHexDigit(bytes.get(next + offset)))
							return -1;
					next += 6;
				case _:
					return -1;
			}
		} else
			next++;
	}
	return -1;
}

/** A number at `index`: `-`, then `0` or a digit run without a leading zero, a fraction, an exponent; the index after it, or -1. */
private function scanJsonNumber(bytes:Bytes, index:Int):Int {
	var next = index;
	if (next < bytes.length && bytes.get(next) == "-".code)
		next++;
	if (next >= bytes.length || !isDigit(bytes.get(next)))
		return -1;
	if (bytes.get(next) == "0".code)
		next++;
	else
		while (next < bytes.length && isDigit(bytes.get(next)))
			next++;
	if (next < bytes.length && bytes.get(next) == ".".code) {
		next++;
		if (next >= bytes.length || !isDigit(bytes.get(next)))
			return -1;
		while (next < bytes.length && isDigit(bytes.get(next)))
			next++;
	}
	if (next < bytes.length && (bytes.get(next) == "e".code || bytes.get(next) == "E".code)) {
		next++;
		if (next < bytes.length && (bytes.get(next) == "+".code || bytes.get(next) == "-".code))
			next++;
		if (next >= bytes.length || !isDigit(bytes.get(next)))
			return -1;
		while (next < bytes.length && isDigit(bytes.get(next)))
			next++;
	}
	return next;
}

private function scanJsonLiteral(bytes:Bytes, index:Int, literal:String):Int {
	for (offset in 0...literal.length)
		if (index + offset >= bytes.length || bytes.get(index + offset) != literal.charCodeAt(offset))
			return -1;
	return index + literal.length;
}

/** encoding/json's whitespace: space, tab, line feed and carriage return only. */
private function skipJsonSpace(bytes:Bytes, index:Int):Int {
	var next = index;
	while (next < bytes.length) {
		final code = bytes.get(next);
		if (code != " ".code && code != "\t".code && code != "\n".code && code != "\r".code)
			break;
		next++;
	}
	return next;
}

private inline function isDigit(code:Int):Bool {
	return code >= "0".code && code <= "9".code;
}

private inline function isHexDigit(code:Int):Bool {
	return isDigit(code) || code >= "a".code && code <= "f".code || code >= "A".code && code <= "F".code;
}
