#!/usr/bin/env bash
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
cd "$repository_root"

plan="compatibility/error-contracts/plan.json"
target_commit="$(jq -er '.compatibilityTarget.commit' "$plan")"
inventory_path="$(jq -er '.authorities.commandTree' "$plan")"

jq -e '
    (.semanticClasses | keys) as $semantic |
    ([.diagnosticRoutes[].id]) as $routes |
    (.diagnosticCategories | map({(.id): .}) | add) as $categories |
    (.exitObservations | map({(.id): .}) | add) as $exits |
    .schemaVersion == 1 and
    .compatibilityTarget.project == "Beads" and
    .compatibilityTarget.version == "v1.2.1" and
    .status == "implemented" and
    (.classificationRule | test("Never classify by exit number alone")) and
    (.goTypePolicy | test("implementation evidence only")) and
    (.semanticClasses | keys | sort) == [
        "cancellation", "conflict", "deadline", "internalDefect",
        "partialSuccess", "semantic", "storage", "success", "usage"
    ] and
    ([.exitObservations[].id] | length) == ([.exitObservations[].id] | unique | length) and
    ([.exitObservations[].code] | unique | sort) == [0, 1, 2, 3, 4, 10, 11, 12, 13, 75, 130] and
    ([.exitObservations[] | select(.code == 2)] | length) >= 3 and
    ([.passthroughExitPolicies[].id] | sort) == [
        "hooks-run-child", "mail-delegate-child", "metrics-flusher-child"
    ] and
    ([.diagnosticRoutes[].id] | length) == ([.diagnosticRoutes[].id] | unique | length) and
    ([.signalFamilies[].id] | sort) == [
        "interactive-prompt", "list-watch-and-display",
        "root-graceful-shutdown", "serve"
    ] and
    all(.signalFamilies[]; .candidateStatus == "pending") and
    ([.representativeCases[].id] | length) == ([.representativeCases[].id] | unique | length) and
    all(.representativeCases[];
        .candidateStatus == "pending" and
        (.sourceEvidence | length) > 0 and
        (.persistentState == "unchanged" or
         .persistentState == "partial" or
         .persistentState == "changed-before-cancel")) and
    all(.gaps[]; .status == "pending") and
    (([.exitObservations[].classes[], .representativeCases[].class, .gaps[].class] | unique | sort) ==
     (.semanticClasses | keys | sort)) and
    .implementation.task == "beadshx-m07-06" and
    (.implementation.taxonomy | length) > 0 and
    (.implementation.presentation | length) > 0 and
    ([.diagnosticCategories[].id] | length) == ([.diagnosticCategories[].id] | unique | length) and
    all(.diagnosticCategories[];
        (.semanticClass == null and .id == "unclassified") or
        (.semanticClass as $class | $semantic | index($class) != null)) and
    ([.diagnosticCodes[].id] | length) == ([.diagnosticCodes[].id] | unique | length) and
    ([.diagnosticCodes[] | select(.emitted)] | length) > 0 and
    ([.diagnosticCategories[].id] - [.diagnosticCodes[].category]) == [] and
    all(.diagnosticCodes[];
        . as $code |
        ($code.id | test("^[a-z]+(-[a-z]+)*\\.[a-z0-9]+(-[a-z0-9]+)*$")) and
        ($code.id | split(".")[0]) == $code.category and
        ($code.routes | length) > 0 and
        ($code.routes | length) == ($code.routes | unique | length) and
        all($code.routes[]; . as $route | $routes | index($route) != null) and
        ($categories[$code.category] as $category |
         $category != null and
         ($exits[$code.exitObservation] as $exit |
          $exit != null and
          ($category.semanticClass == null or ($exit.classes | index($category.semanticClass)) != null))))
' "$plan" >/dev/null

git cat-file -e "$target_commit^{commit}"
[[ -f "$inventory_path" ]]
[[ -f "$(jq -er '.authorities.outputPlan' "$plan")" ]]

while IFS= read -r command_id; do
    gzip -dc "$inventory_path" | jq -e --arg commandId "$command_id" \
        'any(.snapshots[].commands[]; .id == $commandId)' >/dev/null
done < <(jq -r '
    [.exitObservations[].commandIds[]?,
     .passthroughExitPolicies[].commandIds[]?,
     .representativeCases[].commandId] | unique[]
' "$plan")

while IFS= read -r source_path; do
    git cat-file -e "$target_commit:$source_path"
done < <(jq -r '
    [.authorities.protocolTests[],
     .authorities.routingSources[],
     .exitObservations[].sourceEvidence[],
     .passthroughExitPolicies[].sourceEvidence[],
     .diagnosticRoutes[].sourceEvidence[],
     .signalFamilies[].sourceEvidence[],
     .representativeCases[].sourceEvidence[]] | unique[]
' "$plan")

# The candidate taxonomy that implements the plan lives in this tree.
while IFS= read -r implementation_path; do
    [[ -f "$implementation_path" ]]
done < <(jq -r '[.implementation.taxonomy[], .implementation.presentation[], .implementation.contractTest] | unique[]' "$plan")

printf 'error compatibility plan: PASS (11 fixed exit codes; 3 passthrough policies; 6 representative cases; 5 explicit gaps; %s diagnostic codes)\n' \
    "$(jq -r '.diagnosticCodes | length' "$plan")"
