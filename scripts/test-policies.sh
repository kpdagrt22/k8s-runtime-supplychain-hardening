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

if [[ -z "${KYVERNO_BIN:-}" ]]; then
  KYVERNO_BIN=kyverno
  if [[ -x .ci/bin/kyverno ]]; then
    KYVERNO_BIN=.ci/bin/kyverno
  fi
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

# These ask registries, which takes long. So they run while the rest does.
RENDERED=policies/tests/rendered
declare -A jobs
# Each needs a home of its own: Kyverno keeps the root certificates of Sigstore
# there, locks them, and refuses signed images if it does not get the lock.
homes="$(mktemp -d)"
trap 'rm -rf "${homes}"' EXIT
in_background() { # output file, arguments for Kyverno...
  HOME="$(mktemp -d "${homes}/XXXXXX")" "${KYVERNO_BIN}" "${@:2}" > "$1" 2>&1 &
}
pods() { # images...; writes a pod for each: pod-1, pod-2, ...
  local image i=0
  for image in "$@"; do
    i=$((i + 1))
    printf -- '---\napiVersion: v1\nkind: Pod\nmetadata: {name: pod-%s, namespace: apps}\n' "${i}"
    printf 'spec: {containers: [{name: app, image: "%s"}]}\n' "${image}"
  done
}
GATEWAY=ghcr.io/kpdagrt22/mcp-oauth21-security-gateway
helm template x "${CHART}" --values policies/tests/origin-values.yaml \
  --show-only templates/policies/verify-origin.yaml > "${RENDERED}/origin.yaml"
# The second one is a part of the first, for one kind of machine. Only the whole
# image has a build record. The third one is the demo image, signed but without a
# build record. The others are newer ones, built with build-image.yml: from main, and
# from a branch that nobody had reviewed.
pods "${GATEWAY}:0.3.0" \
  "${GATEWAY}@sha256:ac86a4d36d1446fcb74e6d5982a8c7260e86f13846e1506a5cb19a11a3b75641" \
  "$(sed -n 's/^ *image: //p' policies/tests/red-team/signed-image-pod.yaml)" \
  ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app@sha256:cd8fbf039408eefae4fd7b12a622db2497638cde1467684443c7f15f77dba07b \
  ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app@sha256:2f937e4e826d6591fa15779d332ea182d3fd4cd36517dd7a51b4e66f1d00706e \
  > "${RENDERED}/origin-pods.yaml"
in_background "${RENDERED}/origin.txt" apply "${RENDERED}/origin.yaml" --resource "${RENDERED}/origin-pods.yaml"
jobs[origin]=$!
for name in policies sandboxing; do
  in_background "${RENDERED}/${name}.txt" test "${name}/tests"
  jobs[${name}]=$!
done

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

check "a shared workflow without its own refs" refuses "needs workflowRefs" \
  --values policies/tests/origin-values.yaml \
  --set 'policies.verifyOrigin.images[0].workflow=acme/build/.github/workflows/build.yml'

exception=(--values tests/cluster/exceptions.yaml --set)
check "an exception without an owner" refuses "owner" "${exception[@]}" 'exceptions[0].owner=null'
check "an exception without an end" refuses "until" "${exception[@]}" 'exceptions[0].until=null'
check "an exception that ends on a wrong day" refuses "until" "${exception[@]}" 'exceptions[0].until=2027-02-30'
check "an exception for a policy that does not exist" refuses "policy" "${exception[@]}" 'exceptions[0].policy=disallow-hostpaths'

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

echo "==> An image can be written in several ways"
result() { # helm arguments... -- images...; prints how many pods pass and fail
  local settings=()
  while [[ "$1" != "--" ]]; do settings+=("$1"); shift; done
  shift
  helm template x "${CHART}" --set policies.disallowLatestTag.mode=off \
    --set policies.disallowPrivileged.mode=off --set policies.disallowHostPath.mode=off \
    "${settings[@]}" --show-only 'templates/policies/*.yaml' > "${RENDERED}/names.yaml"
  pods "$@" > "${RENDERED}/names-pods.yaml"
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

echo "==> The origin of an image"
wait "${jobs[origin]}" || true # refused images are an error for this tool
origins="$(< "${RENDERED}/origin.txt")"
reason() { # policy, pod; prints why it was refused
  awk -v head="policy verify-origin-$1 -> resource apps/Pod/$2 failed:" '
    found { print; exit } $0 == head { found = 1 }' <<< "${origins}" | grep -oE 'need a build record|must be built from' || true
}
check "the right origin is accepted" is "$(reason right pod-1)" ""
check "an image without a build record is refused" is "$(reason right pod-2)" "need a build record"
check "a signature alone is not enough" is "$(reason only-signed pod-3)" "need a build record"
check "another workflow is refused" is "$(reason other-workflow pod-1)" "need a build record"
check "another branch is refused" is "$(reason other-branch pod-1)" "must be built from"
check "another repository is refused" is "$(reason other-repository pod-1)" "must be built from"
check "an image from the workflow for all repositories is accepted" is "$(reason shared-workflow pod-4)" ""
check "an image from a branch that is not in the list is refused" is \
  "$(reason shared-workflow pod-5)" "must be built from"
check "the same workflow, used by another repository, is refused" is \
  "$(reason shared-workflow-stranger pod-4)" "must be built from"
# 7 policies and 5 pods. A policy passes a pod whose image it does not check.
check "nothing else is refused" grep -q 'pass: 20, fail: 15, warn: 0, error: 0' <<< "${origins}"

echo "==> What the policies accept and refuse"
for name in policies sandboxing; do
  status=0
  wait "${jobs[${name}]}" || status=$?
  cat "${RENDERED}/${name}.txt"
  check "${name}/tests" test "${status}" = 0
done

echo "==> Exceptions"
excepted() { # helm arguments...; prints the exceptions
  helm template x "${CHART}" --values tests/cluster/exceptions.yaml "$@" |
    awk '/^kind: PolicyException/ { found = 1 } found && /^  name: / { print $2; found = 0 }' | paste -sd ' '
}
check "both are installed" is "$(excepted)" "node-files other-registry"
check "one that has ended is not" is "$(excepted --set 'exceptions[0].until=2020-12-31')" "other-registry"
check "the last day still counts" is "$(excepted --set "exceptions[0].until=$(date -u +%F)")" "node-files other-registry"

if (( failed > 0 )); then
  echo "==> The output about the origin of an image"
  cat "${RENDERED}/origin.txt"
  exit 1
fi
