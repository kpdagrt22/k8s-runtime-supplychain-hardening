#!/usr/bin/env bash
# Shows which workloads in the cluster would not start again if the policies of
# charts/workload-policies blocked, and which ones have an exception and until when.
# Only reads. Needs kubectl and jq.
#
# Exit code: 0 nothing would break, 1 something would break, 2 cannot tell yet.
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: scripts/what-would-break.sh [options]

  -n, --namespace <name>     Only this namespace
      --owner-label <label>  Also show the value of this label, for example "team".
                             It is read from the pod, or else from its namespace.
      --json                 Print JSON instead of a table
  -h, --help                 Show this help
USAGE
}

namespace=""
owner_label=""
format=table
while [[ $# -gt 0 ]]; do
  case "$1" in
    -n | --namespace | --owner-label)
      if [[ -z "${2:-}" ]]; then
        echo "error: $1 needs a value" >&2
        exit 2
      fi
      if [[ "$1" == --owner-label ]]; then owner_label="$2"; else namespace="$2"; fi
      shift
      ;;
    --json) format=json ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

for tool in kubectl jq; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "error: ${tool} is not installed" >&2
    exit 2
  fi
done

work="$(mktemp -d)"
trap 'rm -rf "${work}"' EXIT

get() { # file, kubectl arguments...
  if ! kubectl get "${@:2}" -o json > "${work}/$1.json"; then
    echo "error: cannot read: ${*:2}" >&2
    exit 2
  fi
}
scope=(--all-namespaces)
if [[ -n "${namespace}" ]]; then
  scope=(--namespace "${namespace}")
fi
get policies validatingpolicies.policies.kyverno.io,imagevalidatingpolicies.policies.kyverno.io \
  --selector app.kubernetes.io/name=workload-policies --show-managed-fields
get exceptions policyexceptions.policies.kyverno.io --all-namespaces
get namespaces namespaces
get reports policyreports.wgpolicyk8s.io "${scope[@]}"
get pods pods "${scope[@]}"
get controllers deployments.apps,statefulsets.apps,daemonsets.apps,replicasets.apps,jobs.batch,cronjobs.batch \
  "${scope[@]}"

jq -n --arg ownerLabel "${owner_label}" --arg namespace "${namespace}" \
  --slurpfile policies "${work}/policies.json" --slurpfile namespaces "${work}/namespaces.json" \
  --slurpfile exceptions "${work}/exceptions.json" \
  --slurpfile reports "${work}/reports.json" --slurpfile pods "${work}/pods.json" \
  --slurpfile controllers "${work}/controllers.json" '
  def key: "\(.kind)/\(.namespace)/\(.name)";
  def parent: (.metadata.ownerReferences // []) | map(select(.controller)) | first;

  # Does a label selector match these labels?
  def selects($labels):
    ((.matchLabels // {}) | to_entries | all($labels[.key] == .value)) and
    ((.matchExpressions // []) | all(
      $labels[.key] as $value |
      if .operator == "In" then $value != null and any(.values[]; . == $value)
      elif .operator == "NotIn" then all(.values[]; . != $value)
      elif .operator == "Exists" then $value != null
      else $value == null end));

  # The message of a signature check repeats a long text for each signer.
  def short:
    if contains("; verification details: ") then
      split("; verification details: ") |
      "\(.[0]): \([.[1] | scan("image \"([^\"]+)\"")[]] | unique | join(", "))"
    else . end | gsub("\\s+"; " ");

  ($namespaces[0].items | map({key: .metadata.name, value: (.metadata.labels // {})}) | from_entries) as $labels |
  ($policies[0].items | map({
    name: .metadata.name,
    blocks: (.spec.validationActions | index("Deny") != null),
    selector: (.spec.matchConstraints.namespaceSelector // {}),
    changed: ([.metadata.managedFields[]? | select(.subresource != "status") | .time | fromdate] | max // 0),
    # For example "deployments". Kyverno checks these like their pods.
    controllers: (.spec.autogen.podControllers.controllers // [])
  })) as $policies |

  # Jobs that are done do not start again.
  ($controllers[0].items
    | map(select(any(.status.conditions[]?; (.type == "Complete" or .type == "Failed") and .status == "True") | not)
      | . as $item | {key: ({kind} + .metadata | key), value: ({kind, labels: {}} + .metadata + {parent: parent})})
    | from_entries) as $controllers |
  ($pods[0].items
    | map(select(.status.phase == "Running" or .status.phase == "Pending")
      | {key: ({kind: "Pod"} + .metadata | key), value: ({kind: "Pod", labels: {}} + .metadata + {parent: parent})})
    | from_entries) as $pods |

  # From a pod up to what a person has written, for example a Deployment.
  def workload: .namespace as $namespace |
    if .parent then ($controllers[.parent + {namespace: $namespace} | key] // .parent) as $up |
      if $up.parent then $up + {namespace: $namespace} | workload else "\($up.kind)/\($up.name)" end
    else "\(.kind)/\(.name)" end;

  # Everything that the policies look at.
  [($pods, $controllers)[] | . as $object | $policies[]
    | select(.selector | selects($labels[$object.namespace] // {}))
    | select($object.kind == "Pod" or any(.controllers[]; . == ($object.kind | ascii_downcase) + "s"))
    | {policy: .name, changed, key: ($object | key), object: $object}] as $toCheck |
  ($reports[0].items | map(select(.scope) | (.scope | key) as $key | .results[]? |
    {key: "\($key) \(.policy)", value: {result, time: .timestamp.seconds, message: (.message | short)}})
    | from_entries) as $results |
  # A result from before the last change of the policy does not count.
  ($toCheck | map(.changed as $changed | . + {found: ($results["\(.key) \(.policy)"]
    | select(. == null or .time >= $changed) // null)})) as $toCheck |
  {
    policies: ($policies | map({name, blocks})),
    podsChecked: ($toCheck | map(select(.found and .object.kind == "Pod") | .key) | unique | length),
    wouldBreak: ($toCheck
      # An error counts too: a policy that blocks also refuses what it cannot check.
      | map(select(.found.result == "fail" or .found.result == "error"))
      | map(. + {namespace: .object.namespace, workload: (.object | workload)})
      | group_by([.namespace, .workload, .policy])
      | map(. as $group | .[0] | {
          namespace, workload, policy,
          pods: ($group | map(select(.object.kind == "Pod")) | length),
          message: ($group | map(.found.message) | unique | join("; "))
        } + if $ownerLabel == "" then {} else {owner: (
          [$group[].object.labels[$ownerLabel], $labels[.namespace][$ownerLabel]]
          | map(select(.)) | first // "-")} end)),
    # Also those that somebody made without the chart. They have no workload.
    exceptions: ($exceptions[0].items
      | map(. as $exception | (.spec.expiresAt // null) as $until | (.spec.properties // {}) as $properties
        | ($properties.workload // "" | index("/")) as $slash | .spec.policyRefs[]? | {
          policy: .name,
          namespace: (if $slash then $properties.workload[:$slash] else null end),
          workload: (if $slash then $properties.workload[$slash + 1:]
            else "PolicyException \($exception.metadata.namespace)/\($exception.metadata.name)" end),
          until: $until,
          daysLeft: (if $until then ($until | fromdate) - now | . / 86400 | floor else null end),
          owner: ($properties.owner // null),
          reason: ($properties.reason // null)
        })
      | map(select(.policy as $policy | any($policies[]; .name == $policy)))
      | map(select($namespace == "" or .namespace == null or .namespace == $namespace))
      | sort_by([.until == null, .until])),
    notChecked: ($toCheck | map(select(.found | not)
      | {namespace: .object.namespace, object: "\(.object.kind)/\(.object.name)", policy})),
    nobodyLooks: ($namespace != "" and
      ($labels[$namespace] == null or (any($policies[]; .selector | selects($labels[$namespace])) | not)))
  }' > "${work}/result.json"

is() { jq -e "$1" "${work}/result.json" >/dev/null; }
if is '.policies == []'; then
  echo "error: the chart workload-policies is not installed, so nothing was checked" >&2
  exit 2
fi
if is '.nobodyLooks'; then
  echo "error: no policy looks at the namespace ${namespace}" >&2
  exit 2
fi

table() { # pads all columns but the last; not every system has `column`
  awk -F '\t' '
    { for (i = 1; i < NF; i++) if (length($i) > width[i]) width[i] = length($i); line[NR] = $0 }
    END { for (n = 1; n <= NR; n++) { count = split(line[n], cell, "\t")
      for (i = 1; i < count; i++) printf "%-" width[i] + 2 "s", cell[i]; print cell[count] } }'
}

if [[ "${format}" == json ]]; then
  jq 'del(.nobodyLooks)' "${work}/result.json"
else
  if ! is '.wouldBreak == []'; then
    jq -r '
      (.wouldBreak[0] // {} | has("owner")) as $owner |
      (["NAMESPACE", "WORKLOAD", "PODS"] + (if $owner then ["OWNER"] else [] end) + ["POLICY", "WHY"]),
      (.wouldBreak[] | [.namespace, .workload, (.pods | tostring)]
        + (if $owner then [.owner] else [] end) + [.policy, .message])
      | @tsv' "${work}/result.json" | table
    echo
  fi
  if ! is '.exceptions == []'; then
    echo "Exceptions:"
    jq -r '
      ["NAMESPACE", "WORKLOAD", "POLICY", "UNTIL", "OWNER", "REASON"],
      (.exceptions[] | [.namespace // "?", .workload, .policy,
        (if .until == null then "no end"
         elif .daysLeft < 0 then "\(.until[:10]) (ended)"
         elif .daysLeft == 0 then "\(.until[:10]) (today)"
         else "\(.until[:10]) (\(.daysLeft) days)" end),
        .owner // "?", .reason // "?"])
      | @tsv' "${work}/result.json" | table
    echo
  fi
  jq -r '
    def count($n; $one; $many): "\($n) " + if $n == 1 then $one else $many end;
    (.policies | map(select(.blocks) | .name)) as $blocking |
    (.wouldBreak | map([.namespace, .workload]) | unique | length) as $broken |
    "Checked \(count(.podsChecked; "pod"; "pods")) and what creates them against \(count(.policies | length; "policy"; "policies")).",
    (if $blocking == [] then "No policy blocks yet." else "Already blocking: \($blocking | join(", "))." end),
    (if $broken > 0 then "\(count($broken; "workload"; "workloads")) would not start again."
     elif .notChecked == [] then "Nothing would break." else empty end)
  ' "${work}/result.json"
fi

if ! is '.notChecked == []'; then
  jq -r '(.notChecked | group_by([.namespace, .object])) as $missing |
    "",
    "THIS IS NOT COMPLETE. Kyverno has not checked \($missing | length) of the pods and workloads yet:",
    ($missing[:5][] | "  \(.[0].namespace) \(.[0].object)"),
    (if ($missing | length) > 5 then "  ..." else empty end),
    "It needs about a minute after an install or a change. Run this again."' "${work}/result.json" >&2
  exit 2
fi
is '.wouldBreak == []' || exit 1
