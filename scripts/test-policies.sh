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
  --set "${signer}.name=a" --set "${signer}.images={ghcr.io/acme/*}"
check "an identity without a subject" refuses "signers" \
  --set "${signer}.name=a" --set "${signer}.images={ghcr.io/acme/*}" \
  --set "${signer}.signers[0].identity.issuer=https://accounts.google.com"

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
echo "==> What the policies accept and refuse"
check "policies/tests" "${KYVERNO_BIN}" test policies/tests
check "sandboxing/tests" "${KYVERNO_BIN}" test sandboxing/tests

exit "${failed}"
