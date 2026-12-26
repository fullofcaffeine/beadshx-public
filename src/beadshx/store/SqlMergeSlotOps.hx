package beadshx.store;

import beadshx.cli.MergeSlotRules;
import beadshx.cli.MergeSlotRules.MergeSlotAcquireResult;
import beadshx.cli.MergeSlotRules.MergeSlotCreateResult;
import beadshx.cli.MergeSlotRules.MergeSlotMeta;
import beadshx.store.CreateRules.CreateIssueInput;
import beadshx.store.CreateRules.CreateIssueRequest;
import beadshx.store.UpdateRules.UpdateFieldValue;
import beadshx.store.UpdateRules.UpdateIssuePatch;
import beadshx.store.UpdateRules.UpdateIssueRequest;
import beadshx.store.uow.UnitOfWorkTx;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkBodyOutcome;
import beadshx.store.uow.UnitOfWorkTypes.UnitOfWorkFailureKind;

/**
	Haxe-owned SQL operations for `bd merge-slot create`, `acquire`, and `release`
	over `EmbeddedWriteAccess.runTx` (`internal/storage/merge_slot.go`,
	`beadshx-m13-05`).

	Why: executes all merge-slot SQL reads, issue creation, cosmetic `gt:slot`
	labeling, and atomic acquire/wait/release metadata transitions inside
	`EmbeddedWriteAccess.runTx` using existing SQL readers/writers
	(`SqlCustomConfigReader`, `SqlIssueReader`, `SqlCreateWriter`,
	`SqlLabelWriter`, `SqlUpdateWriter`) with ZERO new methods on
	`EmbeddedWritePort` or `EmbeddedStorePort`.
**/
@:goNative
final class SqlMergeSlotOps {
	/**
		Creates the workspace merge-slot bead `<prefix>-merge-slot` idempotently
		inside a single unit-of-work transaction (`storage.MergeSlotCreateImpl`,
		`internal/storage/merge_slot.go:37-61`).

		If the slot bead already exists, returns its existing ID and status
		without mutating the store. Otherwise creates it as an open P0 task and
		attaches the cosmetic `"gt:slot"` label (ignoring any label error).

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name (empty uses workspace default).
		@param actor Resolved actor for audit events.
		@param yamlCustomStatuses Layered YAML custom status names.
		@param yamlCustomTypes Layered YAML custom issue type names.
		@param yamlInfraTypes Layered YAML infrastructure type names.
		@return Created or existing merge-slot bead summary, or a storage error.
	**/
	public static function createSlot(beadsDir:String, databaseName:String, actor:String, yamlCustomStatuses:Array<String>, yamlCustomTypes:Array<String>,
			yamlInfraTypes:Array<String>):StoreResult<MergeSlotCreateResult> {
		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> createSlotInTx(tx, actor, yamlCustomStatuses, yamlCustomTypes, yamlInfraTypes), "");
	}

	/**
		Attempts to acquire the workspace merge-slot bead atomically inside one
		unit-of-work transaction (`storage.MergeSlotAcquireImpl`,
		`internal/storage/merge_slot.go:83-150`).

		When the slot is open, transitions it to `in_progress`, writes `holder`
		while preserving existing `waiters`, and commits with upstream's exact
		Dolt commit message (`"bd: acquire merge slot <id> for <holder>"`). When
		held and `wait == true`, deduplicates and appends `holder` to `waiters`.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param holder Non-empty requester identity.
		@param actor Resolved actor for audit events.
		@param nodeId Local node identity for `UpdateIssueRequest`.
		@param wait Whether `--wait` was passed.
		@param yamlCustomStatuses Layered YAML custom status names.
		@param yamlCustomTypes Layered YAML custom issue type names.
		@return Acquire/wait/held outcome, or an error if the slot is missing or SQL fails.
	**/
	public static function acquireSlot(beadsDir:String, databaseName:String, holder:String, actor:String, nodeId:String, wait:Bool,
			yamlCustomStatuses:Array<String>, yamlCustomTypes:Array<String>):StoreResult<MergeSlotAcquireResult> {
		if (holder == "")
			return Failure("merge-slot acquire: holder must not be empty");

		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> acquireSlotInTx(tx, holder, actor, nodeId, wait, yamlCustomStatuses, yamlCustomTypes),
			"");
	}

	/**
		Releases the workspace merge-slot bead atomically inside one unit-of-work
		transaction (`storage.MergeSlotReleaseImpl`,
		`internal/storage/merge_slot.go:153-186`).

		Verifies `holder` against `meta.holder` BEFORE checking whether the slot
		is already open, clears `holder` while preserving `waiters`, resets
		`status` to `"open"`, and commits with `"bd: release merge slot <id>"`.

		@param beadsDir Active `.beads` workspace directory.
		@param databaseName Selected database name.
		@param holder Optional `--holder` verification identity (empty skips check).
		@param actor Resolved actor for audit events.
		@param nodeId Local node identity for `UpdateIssueRequest`.
		@param yamlCustomStatuses Layered YAML custom status names.
		@param yamlCustomTypes Layered YAML custom issue type names.
		@return Canonical slot bead ID on success, or an error message.
	**/
	public static function releaseSlot(beadsDir:String, databaseName:String, holder:String, actor:String, nodeId:String, yamlCustomStatuses:Array<String>,
			yamlCustomTypes:Array<String>):StoreResult<String> {
		return EmbeddedWriteAccess.runTx(beadsDir, databaseName, tx -> releaseSlotInTx(tx, holder, actor, nodeId, yamlCustomStatuses, yamlCustomTypes), "");
	}

	// =========================================================================
	// Transactional Bodies
	// =========================================================================

	static function createSlotInTx(tx:UnitOfWorkTx, actor:String, yamlCustomStatuses:Array<String>, yamlCustomTypes:Array<String>,
			yamlInfraTypes:Array<String>):UnitOfWorkBodyOutcome<MergeSlotCreateResult> {
		final slotId = readSlotIdInTx(tx);

		switch SqlIssueReader.readIssueInTx(tx.context, tx.readTxForQuery(), slotId, false) {
			case Success(existing):
				return TxCommit({id: existing.id, status: existing.status, created: false}, "");
			case Failure(msg) if (!MergeSlotRules.isNotFoundError(msg)):
				return TxAbort(StorageError, msg);
			case Failure(_):
		}

		final issueInput:CreateIssueInput = {
			id: slotId,
			title: MergeSlotRules.MERGE_SLOT_TITLE,
			description: MergeSlotRules.MERGE_SLOT_DESCRIPTION,
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "open",
			priority: MergeSlotRules.MERGE_SLOT_PRIORITY,
			issueType: MergeSlotRules.MERGE_SLOT_ISSUE_TYPE,
			assignee: "",
			owner: "",
			estimatedMinutes: IntAbsent,
			createdBy: "",
			externalRef: null,
			sourceRepo: "",
			sourceSystem: "",
			metadata: null,
			labels: [],
			ephemeral: false,
			noHistory: false,
			storageClass: "",
			wispType: "",
			molType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			dueAt: null,
			deferUntil: null,
			idPrefix: "",
			prefixOverride: ""
		};

		final createRequest:CreateIssueRequest = {
			actor: actor,
			issue: issueInput,
			parentId: "",
			inheritLabelsFromParent: false,
			dependencies: [],
			waitsFor: null,
			forceIdPrefix: true,
			idPrefixOverride: "",
			yamlCustomStatuses: yamlCustomStatuses,
			yamlCustomTypes: yamlCustomTypes,
			yamlInfraTypes: yamlInfraTypes
		};

		final createdIssue = switch SqlCreateWriter.createIssueInTx(tx, createRequest, false) {
			case TxAbort(kind, msg):
				return TxAbort(kind, 'merge-slot create: ${msg}');
			case TxCommit(created, _):
				created.issue;
		};

		// Cosmetic label: upstream ignores AddLabel failures (`internal/storage/merge_slot.go:56-59`).
		switch SqlLabelWriter.addLabelsInTx(tx, slotId, [MergeSlotRules.MERGE_SLOT_LABEL], actor, false) {
			case TxCommit(_, _):
			case TxAbort(_, _):
		}

		return TxCommit({id: createdIssue.id, status: createdIssue.status, created: true}, "");
	}

	static function acquireSlotInTx(tx:UnitOfWorkTx, holder:String, actor:String, nodeId:String, wait:Bool, yamlCustomStatuses:Array<String>,
			yamlCustomTypes:Array<String>):UnitOfWorkBodyOutcome<MergeSlotAcquireResult> {
		final slotId = readSlotIdInTx(tx);
		final slot = switch SqlIssueReader.readIssueInTx(tx.context, tx.readTxForQuery(), slotId, false) {
			case Success(issue):
				issue;
			case Failure(msg) if (MergeSlotRules.isNotFoundError(msg)):
				return TxAbort(NotFound, 'merge slot not found: ${slotId} (run \'bd merge-slot create\' first)');
			case Failure(msg):
				return TxAbort(StorageError, msg);
		};

		final rawMeta = slot.metadata.wireValue();
		final meta = MergeSlotRules.parseSlotMeta(rawMeta);

		return switch MergeSlotRules.planAcquire(slotId, slot.status, meta, holder, wait) {
			case AcquireRejectedHeld(result):
				TxCommit(result, "");
			case AcquireQueueWaiter(nextMeta, changed, result):
				if (changed) {
					final req = buildSlotUpdateRequest(slotId, FieldUnset, rawMeta, nextMeta, actor, nodeId, yamlCustomStatuses, yamlCustomTypes);
					switch SqlUpdateWriter.updateIssueInTx(tx, req, false) {
						case TxAbort(kind, msg):
							return TxAbort(kind, 'failed to add to waiters: ${msg}');
						case TxCommit(_, _):
					}
				}
				final commitMsg = tx.hasVersionedDirtyTables() ? 'bd: acquire merge slot ${slotId} for ${holder}' : "";
				TxCommit(result, commitMsg);
			case AcquireGrant(nextStatus, nextMeta, result):
				final req = buildSlotUpdateRequest(slotId, FieldSet(nextStatus), rawMeta, nextMeta, actor, nodeId, yamlCustomStatuses, yamlCustomTypes);
				switch SqlUpdateWriter.updateIssueInTx(tx, req, false) {
					case TxAbort(kind, msg):
						return TxAbort(kind, 'failed to acquire slot: ${msg}');
					case TxCommit(_, _):
				}
				final commitMsg = tx.hasVersionedDirtyTables() ? 'bd: acquire merge slot ${slotId} for ${holder}' : "";
				TxCommit(result, commitMsg);
		};
	}

	static function releaseSlotInTx(tx:UnitOfWorkTx, holder:String, actor:String, nodeId:String, yamlCustomStatuses:Array<String>,
			yamlCustomTypes:Array<String>):UnitOfWorkBodyOutcome<String> {
		final slotId = readSlotIdInTx(tx);
		final slot = switch SqlIssueReader.readIssueInTx(tx.context, tx.readTxForQuery(), slotId, false) {
			case Success(issue):
				issue;
			case Failure(msg) if (MergeSlotRules.isNotFoundError(msg)):
				return TxAbort(NotFound, 'merge slot not found: ${slotId}');
			case Failure(msg):
				return TxAbort(StorageError, msg);
		};

		final rawMeta = slot.metadata.wireValue();
		final meta = MergeSlotRules.parseSlotMeta(rawMeta);

		return switch MergeSlotRules.planRelease(slotId, slot.status, meta, holder) {
			case ReleaseError(message):
				TxAbort(ValidationFailed, message);
			case ReleaseNoOp:
				TxCommit(slotId, "");
			case ReleaseClearHolder(nextStatus, nextMeta):
				final req = buildSlotUpdateRequest(slotId, FieldSet(nextStatus), rawMeta, nextMeta, actor, nodeId, yamlCustomStatuses, yamlCustomTypes);
				switch SqlUpdateWriter.updateIssueInTx(tx, req, false) {
					case TxAbort(kind, msg):
						return TxAbort(kind, msg);
					case TxCommit(_, _):
				}
				final commitMsg = tx.hasVersionedDirtyTables() ? 'bd: release merge slot ${slotId}' : "";
				TxCommit(slotId, commitMsg);
		};
	}

	// =========================================================================
	// Helpers
	// =========================================================================

	static function readSlotIdInTx(tx:UnitOfWorkTx):String {
		final prefix = switch SqlCustomConfigReader.readSetting(tx.context, tx.readTxForQuery(), "issue_prefix") {
			case Success(value): value;
			case Failure(_): "";
		};
		return MergeSlotRules.deriveSlotId(prefix);
	}

	static function buildSlotUpdateRequest(slotId:String, statusField:UpdateFieldValue<String>, existingMetaRaw:String, nextMeta:MergeSlotMeta, actor:String,
			nodeId:String, yamlCustomStatuses:Array<String>, yamlCustomTypes:Array<String>):UpdateIssueRequest {
		final metaSpec = MergeSlotRules.buildMetadataPatch(existingMetaRaw, nextMeta);
		final base = UpdateRules.emptyPatch();
		final patch:UpdateIssuePatch = {
			title: base.title,
			description: base.description,
			design: base.design,
			acceptanceCriteria: base.acceptanceCriteria,
			notes: base.notes,
			appendNotes: base.appendNotes,
			specId: base.specId,
			awaitId: base.awaitId,
			status: statusField,
			priority: base.priority,
			issueType: base.issueType,
			assignee: base.assignee,
			owner: base.owner,
			closedBySession: base.closedBySession,
			estimatedMinutes: base.estimatedMinutes,
			externalRef: base.externalRef,
			dueAt: base.dueAt,
			deferUntil: base.deferUntil,
			labels: base.labels,
			parentId: base.parentId,
			metadata: {
				mergeJson: null,
				setEntries: metaSpec.setEntries,
				unsetKeys: metaSpec.unsetKeys
			},
			persistence: base.persistence
		};

		return {
			actor: actor,
			issueId: slotId,
			nodeId: nodeId,
			patch: patch,
			claim: false,
			forceAssigneeTransfer: false,
			forceClosePolicy: false,
			expectedAssigneeSet: false,
			expectedAssignee: "",
			expectedStatus: null,
			expectedVersion: null,
			provenance: "",
			yamlCustomStatuses: yamlCustomStatuses,
			yamlCustomTypes: yamlCustomTypes
		};
	}
}
