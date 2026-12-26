#!/usr/bin/env bash
# Tests the policies in charts/workload-policies without a cluster. Needs helm and
# the Kyverno command line tool (KYVERNO_BIN, .ci/bin/kyverno or PATH).
#
# With --render-only, it only writes the policies with the settings of this
# repository to policies/tests/rendered/policies.yaml.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
CHART=charts/workload-policies

# Only the policies: the Kyverno tool stops at anything else.
mkdir -p policies/tests/rendered
helm template workload-policies "${CHART}" --namespace security \
  --values policies/workload-policies-values.yaml \
  --show-only 'templates/policies/*.yaml' > policies/tests/rendered/policies.yaml
if [[ "${1:-}" == "--render-only" ]]; then
  exit 0
fi

failed=0
check() { # description, command...
  if "${@:2}"; then
    echo "PASS  $1"
  else
    echo "FAIL  $1"
    failed=1
  fi
}

echo "==> The chart refuses settings that are wrong"
refuses() { # part of the error, helm arguments...
  local output
  if output="$(helm template x "${CHART}" "${@:2}" 2>&1)"; then
    return 1
  fi
  grep -q -- "$1" <<< "${output}"
}
signer='policies.verifySignatures.images[0]'
check "a mode with a typo" refuses "mode" --set mode=blok
check "a mode with a typo for one policy" refuses "mode" --set policies.disallowHostPath.mode=on
check "a policy that does not exist" refuses "disallowRoot" --set policies.disallowRoot.mode=block
check "namespaces and a selector at the same time" refuses "not both" \
  --set 'namespaces={apps}' --set namespaceSelector.matchLabels.team=a
check "signed images without a signer" refuses "signers" \
  --set "${signer}.name=a" --set "${signer}.images={ghcr.io/acme}"
check "an identity without a subject" refuses "signers" \
  --set "${signer}.name=a" --set "${signer}.images={ghcr.io/acme}" \
  --set "${signer}.signers[0].identity.issuer=https://accounts.google.com"

for name in 'ghcr.io/acme/*' ghcr.io/acme/ acme/app nginx https://ghcr.io/acme; do
  check "the registry ${name}" refuses "registries" \
    --set "policies.allowedRegistries.registries={${name}}"
done

echo "==> The modes"
actions() { # policy, helm arguments...; prints action and failure policy
  helm template x "${CHART}" "${@:2}" | awk -v policy="name: $1" '
    /^---/ { found = 0 }
    $0 ~ policy "$" { found = 1 }
    found && /validationActions|failurePolicy/ { printf "%s ", $0 }' | tr -s ' '
}
is() { [[ "$1" == "$2" ]] || { echo "      got: $1"; return 1; }; }
REPORT=" validationActions: [Audit, Warn] failurePolicy: Ignore "
BLOCK=" validationActions: [Deny] failurePolicy: Fail "
check "without settings, a policy only reports" is "$(actions disallow-hostpath)" "${REPORT}"
check "blocking can be switched on for all" is "$(actions disallow-hostpath --set mode=block)" "${BLOCK}"
check "and for one policy" is "$(actions disallow-hostpath --set policies.disallowHostPath.mode=block)" "${BLOCK}"
check "the others then still report" is "$(actions disallow-latest-tag --set policies.disallowHostPath.mode=block)" "${REPORT}"
check "one policy can be switched off" is "$(actions disallow-hostpath --set policies.disallowHostPath.mode=off)" ""

if [[ -z "${KYVERNO_BIN:-}" ]]; then
  KYVERNO_BIN=kyverno
  if [[ -x .ci/bin/kyverno ]]; then
    KYVERNO_BIN=.ci/bin/kyverno
  fi
fi
echo "==> An image can be written in several ways"
RENDERED=policies/tests/rendered
result() { # helm arguments... -- images...; prints how many pods pass and fail
  local settings=() image i=0
  while [[ "$1" != "--" ]]; do settings+=("$1"); shift; done
  shift
  helm template x "${CHART}" --set policies.disallowLatestTag.mode=off \
    --set policies.disallowPrivileged.mode=off --set policies.disallowHostPath.mode=off \
    "${settings[@]}" --show-only 'templates/policies/*.yaml' > "${RENDERED}/names.yaml"
  for image in "$@"; do
    i=$((i + 1))
    printf -- '---\napiVersion: v1\nkind: Pod\nmetadata: {name: pod-%s, namespace: apps}\n' "${i}"
    printf 'spec: {containers: [{name: app, image: "%s"}]}\n' "${image}"
  done > "${RENDERED}/names-pods.yaml"
  "${KYVERNO_BIN}" apply "${RENDERED}/names.yaml" --values-file policies/tests/values.yaml \
    --resource "${RENDERED}/names-pods.yaml" 2>&1 | grep -o 'pass: [0-9]*, fail: [0-9]*' || true
}
BUSYBOX=(busybox:1.37 library/busybox:1.37 docker.io/busybox:1.37
  docker.io/library/busybox:1.37 index.docker.io/library/busybox:1.37)
registries='policies.allowedRegistries.registries'
check "all names of an allowed image are accepted" is \
  "$(result --set "${registries}={docker.io/library/busybox}" -- "${BUSYBOX[@]}")" "pass: 5, fail: 0"
check "names that only look similar are refused" is \
  "$(result --set "${registries}={docker.io/library/busybox,registry.k8s.io,localhost:5000}" -- \
    busybox-fake:1 library/busybox2:1 acme/busybox:1 ghcr.io/library/busybox:1 \
    registry.k8s.io.example.com/pause:1 example.com/registry.k8s.io/pause:1 localhost:5001/app:1)" \
  "pass: 0, fail: 7"
check "without a list, the policy is not installed" is "$(actions allowed-registries)" ""

echo "==> What the policies accept and refuse"
check "policies/tests" "${KYVERNO_BIN}" test policies/tests
check "sandboxing/tests" "${KYVERNO_BIN}" test sandboxing/tests

exit "${failed}"
