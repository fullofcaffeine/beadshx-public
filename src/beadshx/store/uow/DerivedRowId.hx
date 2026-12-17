package beadshx.store.uow;

import haxe.crypto.Sha1;
import haxe.crypto.Sha256;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/**
	Deterministic, clone-stable primary-key derivation for auxiliary history
	tables (`events`, `wisp_events`, `comments`, `compaction_snapshots`).

	Why: upstream `internal/storage/rowid/rowid.go` derives each row's `CHAR(36)`
	RFC-4122 UUIDv5 primary key from its exact column values so independent Dolt
	clones converge without duplicate rows. Matching the namespace, separator,
	prefix encoding, and ordinal rule byte-for-byte guarantees cross-binary parity
	between `bdhx` and `bd-upstream`.

	What: pure, target-neutral Haxe port of `rowid.Digest`, `rowid.New`, and
	`issueops.firstFreeDerivedID`.
**/
final class DerivedRowId {
	/**
		Fixed UUIDv5 namespace `92da14b5-20a8-5252-8eb2-3839e97b2156`
		(`uuid.NewSHA1(uuid.NameSpaceURL, "https://github.com/gastownhall/beads#row-id")`).
	**/
	static final NAMESPACE_BYTES:Array<Int> = [
		0x92, 0xda, 0x14, 0xb5, 0x20, 0xa8, 0x52, 0x52, 0x8e, 0xb2, 0x38, 0x39, 0xe9, 0x7b, 0x21, 0x56
	];

	static inline final SEPARATOR = "\x1f";
	static inline final HEX = "0123456789abcdef";

	/**
		Canonical content digest of one row (`rowid.Digest`):
		each `null` encodes as `"n"`, and each non-null string encodes as
		`"v<utf8-byte-len>:<utf8-bytes>"`, hashed with lowercase hex SHA-256.
	**/
	public static function digest(fields:Array<Null<String>>):String {
		final buffer = new BytesBuffer();
		for (field in fields) {
			if (field == null) {
				buffer.addByte("n".code);
			} else {
				final utf8 = Bytes.ofString(field);
				buffer.addString('v${utf8.length}:');
				buffer.add(utf8);
			}
		}
		final sum = Sha256.make(buffer.getBytes());
		return bytesToHex(sum, 0, sum.length);
	}

	/**
		Deterministic RFC-4122 v5 UUID (`rowid.New`):
		`uuid.NewSHA1(Namespace, []byte(table + "\x1f" + ordinal + "\x1f" + contentDigest))`.
	**/
	public static function newId(table:String, ordinal:Int, contentDigest:String):String {
		final payload = new BytesBuffer();
		for (byte in NAMESPACE_BYTES)
			payload.addByte(byte);
		payload.add(Bytes.ofString('$table$SEPARATOR$ordinal$SEPARATOR$contentDigest'));
		final hash = Sha1.make(payload.getBytes());
		final uuid = Bytes.alloc(16);
		uuid.blit(0, hash, 0, 16);
		// RFC 4122 version 5 (SHA-1) and variant 10xx.
		uuid.set(6, (uuid.get(6) & 0x0f) | 0x50);
		uuid.set(8, (uuid.get(8) & 0x3f) | 0x80);
		return bytesToHex(uuid, 0, 4) + "-" + bytesToHex(uuid, 4, 2) + "-" + bytesToHex(uuid, 6, 2) + "-" + bytesToHex(uuid, 8, 2) + "-"
			+ bytesToHex(uuid, 10, 6);
	}

	/**
		Lowest ordinal whose derived ID is not already present in `taken`
		(`issueops.firstFreeDerivedID`).
	**/
	public static function firstFree(table:String, contentDigest:String, taken:Map<String, Bool>):String {
		var ordinal = 0;
		while (true) {
			final candidate = newId(table, ordinal, contentDigest);
			if (!taken.exists(candidate))
				return candidate;
			ordinal++;
		}
	}

	static function bytesToHex(bytes:Bytes, offset:Int, length:Int):String {
		final out = new StringBuf();
		for (index in offset...(offset + length)) {
			final value = bytes.get(index);
			out.addChar(HEX.charCodeAt((value >> 4) & 0x0f));
			out.addChar(HEX.charCodeAt(value & 0x0f));
		}
		return out.toString();
	}
}
