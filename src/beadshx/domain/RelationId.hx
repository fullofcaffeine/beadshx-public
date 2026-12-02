package beadshx.domain;

import beadshx.domain.RelationTarget.relationTargetText;
import haxe.crypto.Sha1;
import haxe.io.Bytes;
import haxe.io.BytesBuffer;

/**
	The identifier of one dependency row: its `id` column and the `id` field
	of a dependency in JSON, such as `91990ee3-275c-59c5-9291-30f8a8732228`.

	Why: Beads syncs by merging Dolt clones, so two clones must give the same
	edge the same key, or the merge breaks (upstream depid, gastownhall/beads#4259).
	What: the exact bytes of the key. How: `derive` computes it from the
	edge's issue and target as upstream depid.New does; `ofStored` takes the
	stored value, which older databases filled with a random UUID; and
	`isDerivedFrom` is upstream doctor's check that a stored key is the
	derived one (cmd/bd/doctor/fix/dep_keys.go:58). The dependency type is not
	part of the key.
**/
abstract RelationId(String) {
	/** Upstream depid.Namespace (internal/storage/depid/depid.go:26-31), fixed forever. */
	static inline final NAMESPACE = "bdd74eb9a20a554a985b54b8f3e64d8b";

	/** Upstream depid's separator, ASCII Unit Separator, which no issue ID or target holds (internal/storage/depid/depid.go:33-36). */
	static inline final SEPARATOR = "\x1f";

	private inline function new(value:String) {
		this = value;
	}

	/**
		Upstream depid.New (internal/storage/depid/depid.go:38-48): the RFC 4122
		version 5 UUID of `<issue>\x1f<target>` in the beads namespace, as
		google/uuid.NewSHA1 computes it, in lowercase hex.
	**/
	public static function derive(issue:IssueId, target:RelationTarget):RelationId {
		final input = new BytesBuffer();
		input.add(Bytes.ofHex(NAMESPACE));
		input.add(Bytes.ofString(issue.toString() + SEPARATOR + relationTargetText(target)));
		final digest = Sha1.make(input.getBytes());
		// The version (5) in the high bits of byte 6, and the RFC 4122 variant in byte 8.
		digest.set(6, (digest.get(6) & 0x0f) | 0x50);
		digest.set(8, (digest.get(8) & 0x3f) | 0x80);
		final hex = digest.sub(0, 16).toHex();
		return new RelationId('${hex.substr(0, 8)}-${hex.substr(8, 4)}-${hex.substr(12, 4)}-${hex.substr(16, 4)}-${hex.substr(20, 12)}');
	}

	/** A stored key, kept as it is. */
	public static inline function ofStored(raw:String):RelationId {
		return new RelationId(raw);
	}

	/** Whether this key is the one that `derive` gives for the edge; doctor reports a stored key that is not. */
	public function isDerivedFrom(issue:IssueId, target:RelationTarget):Bool {
		return this == derive(issue, target).toString();
	}

	public inline function toString():String {
		return this;
	}
}
