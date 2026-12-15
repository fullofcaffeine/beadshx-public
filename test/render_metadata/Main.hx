import beadshx.cli.Application;
import beadshx.store.StoredMetadata;
import beadshx.store.StoreResult;
import beadshx.store.JsonInteger;
import beadshx.store.IssueLongFields;
import beadshx.relation.RelatedIssue;
import beadshx.store.OptionalInt;

/** Generic issue JSON must preserve each JSON value accepted by upstream metadata. */
@:access(beadshx.cli.Application)
class Main {
	static function main():Void {
		for (testCase in [
			{raw: '[]', expected: '[]'},
			{raw: '[1,true,null]', expected: '[\n      1,\n      true,\n      null\n    ]'},
			{raw: '"text"', expected: '"text"'},
			{raw: '42', expected: '42'},
			{raw: 'false', expected: 'false'},
			{raw: 'null', expected: 'null'},
			{raw: ' {} ', expected: '{}'},
			{raw: '{"key":1}', expected: '{\n      "key": 1\n    }'}
		]) {
			final fields = fieldsOf(Application.renderIssueFields(issue(StoredMetadata.fromSql(testCase.raw))));
			if (fields.indexOf('"metadata": ' + testCase.expected) < 0) {
				Sys.println('metadata mismatch for ${testCase.raw}: ${fields.join("\n")}');
				throw "issue JSON dropped or changed metadata";
			}
		}
		for (raw in [null, "", "{}"]) {
			final fields = fieldsOf(Application.renderIssueFields(issue(StoredMetadata.fromSql(raw))));
			if (fields.join("\n").indexOf('"metadata": ') >= 0)
				throw "absent metadata must remain omitted";
		}
		Sys.println("generic metadata rendering contracts: PASS");
	}

	static function fieldsOf(result:StoreResult<Array<String>>):Array<String> {
		return switch result {
			case Success(fields): fields;
			case Failure(message): throw message;
		};
	}

	static function issue(metadata:StoredMetadata):RelatedIssue {
		final zero = switch JsonInteger.parse("0") {
			case Success(value): value;
			case Failure(message): throw message;
		};
		final longFields:IssueLongFields = {
			contentHash: "",
			isBlocked: false,
			leaseExpiresAt: "",
			heartbeatAt: "",
			leaseGrantedNode: "",
			rowVersion: zero,
			compactionLevel: 0,
			compactedAt: "",
			compactedAtCommit: null,
			originalSize: 0,
			sourceRepo: "",
			sender: "",
			ephemeral: false,
			noHistory: false,
			storageClass: "",
			pinned: false,
			template: false,
			bondedFrom: [],
			awaitType: "",
			awaitId: "",
			timeout: "",
			timeoutNanos: zero,
			waiters: [],
			sourceFormula: "",
			sourceLocation: "",
			workType: "",
			eventKind: "",
			actor: "",
			target: "",
			payload: "",
			isLitePartial: false
		};
		return {
			id: "",
			title: "",
			description: "",
			design: "",
			acceptanceCriteria: "",
			notes: "",
			specId: "",
			status: "",
			priority: 0,
			issueType: "",
			assignee: "",
			owner: "",
			estimatedMinutes: beadshx.store.OptionalIssueInteger.IntegerAbsent,
			createdAt: "",
			createdBy: "",
			updatedAt: "",
			startedAt: "",
			closedAt: "",
			closeReason: "",
			closedBySession: "",
			dueAt: "",
			deferUntil: "",
			externalRef: null,
			sourceSystem: "",
			metadata: metadata,
			wispType: "",
			moleculeType: "",
			longFields: longFields,
			labels: [],
			dependencyType: "blocks"
		};
	}
}
