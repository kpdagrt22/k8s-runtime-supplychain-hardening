#!/usr/bin/env bash
# Reproducible red-team verification harness for Project 4.
#
# Offline mode (default, no cluster required):
#   - verifies pinned Kyverno CLI v1.20.0
#   - runs `kyverno apply` against red-team fixtures proving rejection of
#     unsigned images (ImageValidatingPolicy), privileged pods, :latest tags,
#     and hostPath mounts, plus acceptance of a compliant hardened pod
#   - runs Kyverno policy unit tests (policies + sandboxing)
#   - runs pinned Falco container `--validate` on custom rules (must pass) and
#     the negative fixture (must fail)
#   - prints a structured PASS/FAIL table and exits non-zero on any regression
#
# Live mode (`--live`, operator workstation with kubectl + kubeconfig):
#   - runs `kubectl apply --dry-run=server` on the red-team fixtures expecting
#     admission denial from the Kyverno webhook and acceptance of the compliant
#     fixture (no cluster mutations)
#   - performs read-only checks for Kyverno policies, Falco DaemonSet/ConfigMap,
#     Trivy Operator EKS CIS compliance report, gVisor RuntimeClass, and zero
#     leftover test objects.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURES_DIR="${REPO_ROOT}/policies/tests/red-team"
FALCO_IMAGE="${FALCO_IMAGE:-falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e}"
MODE="offline"

usage() {
  cat <<'EOF'
Usage: scripts/red-team-verify.sh [--offline | --live]

  --offline   Default. Run Kyverno CLI unit/apply checks and pinned Falco
              --validate checks; requires no Kubernetes cluster.
  --live      Operator workstation checks using kubectl. Uses server-side
              dry-run admission requests and read-only cluster queries; does
              not persist test objects.
  -h, --help  Show this help.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --offline)
      MODE="offline"
      ;;
    --live)
      MODE="live"
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "error: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
  shift
done

CHECK_NAMES=()
CHECK_RESULTS=()
CHECK_DETAILS=()

record() {
  CHECK_NAMES+=("$1")
  CHECK_RESULTS+=("$2")
  CHECK_DETAILS+=("$3")
}

print_summary() {
  local pass=0
  local fail=0
  local i
  echo
  printf '%-52s %-6s %s\n' "CHECK" "RESULT" "DETAIL"
  printf '%s\n' "------------------------------------------------------------------------------------------------------------"
  for i in "${!CHECK_NAMES[@]}"; do
    printf '%-52s %-6s %s\n' "${CHECK_NAMES[$i]}" "${CHECK_RESULTS[$i]}" "${CHECK_DETAILS[$i]}"
    if [[ "${CHECK_RESULTS[$i]}" == "PASS" ]]; then
      pass=$((pass + 1))
    else
      fail=$((fail + 1))
    fi
  done
  printf '%s\n' "------------------------------------------------------------------------------------------------------------"
  printf 'Summary: %d passed, %d failed\n' "${pass}" "${fail}"
  if (( fail > 0 )); then
    return 1
  fi
  return 0
}

resolve_kyverno() {
  if [[ -n "${KYVERNO_BIN:-}" ]]; then
    if [[ ! -x "${KYVERNO_BIN}" ]] && ! command -v "${KYVERNO_BIN}" >/dev/null 2>&1; then
      echo "error: KYVERNO_BIN=${KYVERNO_BIN} is not executable" >&2
      exit 1
    fi
  elif [[ -x "${REPO_ROOT}/.ci/bin/kyverno" ]]; then
    KYVERNO_BIN="${REPO_ROOT}/.ci/bin/kyverno"
  elif command -v kyverno >/dev/null 2>&1; then
    KYVERNO_BIN="$(command -v kyverno)"
  else
    echo "error: Kyverno CLI v1.20.0 is required (set KYVERNO_BIN, install .ci/bin/kyverno, or add kyverno to PATH)" >&2
    exit 1
  fi

  local version_output
  version_output="$("${KYVERNO_BIN}" version 2>&1 || true)"
  if ! grep -q 'v1\.20\.0' <<< "${version_output}"; then
    echo "error: Kyverno CLI v1.20.0 is required; got:" >&2
    printf '%s\n' "${version_output}" >&2
    exit 1
  fi
}

run_kyverno_apply_case() {
  local check_name="$1"
  local fixture="$2"
  local expected_policy="$3"
  local expect="$4"
  local output=""
  local rc=0
  local policy_lines=""

  set +e
  output="$("${KYVERNO_BIN}" apply "${REPO_ROOT}/policies/cluster" \
    --resource "${FIXTURES_DIR}/${fixture}" --output-format table 2>&1)"
  rc=$?
  set -e

  if [[ "${expect}" == "deny" ]]; then
    policy_lines="$(grep -F "${expected_policy}" <<< "${output}" || true)"
    if (( rc != 0 )) && grep -q 'Fail' <<< "${policy_lines}"; then
      record "${check_name}" "PASS" "${expected_policy} rejected ${fixture}"
    else
      record "${check_name}" "FAIL" "expected ${expected_policy} to reject ${fixture} (rc=${rc})"
    fi
  else
    if (( rc == 0 )) && ! grep -q 'Fail' <<< "${output}"; then
      record "${check_name}" "PASS" "all policies accepted ${fixture}"
    else
      record "${check_name}" "FAIL" "expected compliant fixture ${fixture} to pass (rc=${rc})"
    fi
  fi
}

run_kyverno_test_case() {
  local check_name="$1"
  local test_dir="$2"
  local output=""
  local rc=0
  local summary_line=""

  set +e
  output="$("${KYVERNO_BIN}" test "${REPO_ROOT}/${test_dir}" 2>&1)"
  rc=$?
  set -e

  summary_line="$(grep -E 'Test Summary:' <<< "${output}" | tail -n 1 || true)"
  if (( rc == 0 )) && grep -q 'Test Summary: .*0 tests failed' <<< "${output}"; then
    record "${check_name}" "PASS" "${summary_line#*Test Summary: }"
  else
    record "${check_name}" "FAIL" "kyverno test ${test_dir} failed (rc=${rc})"
  fi
}

run_falco_case() {
  local check_name="$1"
  local rules_path="$2"
  local expect="$3"
  local output=""
  local rc=0

  if ! command -v docker >/dev/null 2>&1; then
    record "${check_name}" "FAIL" "docker is required to run pinned Falco container"
    return
  fi

  set +e
  output="$(docker run --rm -v "${REPO_ROOT}/falco-rules:/rules:ro" \
    "${FALCO_IMAGE}" /usr/bin/falco --validate "${rules_path}" 2>&1)"
  rc=$?
  set -e

  if [[ "${expect}" == "pass" ]]; then
    if (( rc == 0 )) && grep -q "${rules_path}: Ok" <<< "${output}"; then
      record "${check_name}" "PASS" "${rules_path}: Ok (exit 0)"
    else
      record "${check_name}" "FAIL" "expected ${rules_path} to validate (rc=${rc})"
    fi
  else
    if (( rc != 0 )) && grep -q "${rules_path}: Invalid" <<< "${output}"; then
      record "${check_name}" "PASS" "${rules_path}: Invalid (exit ${rc})"
    else
      record "${check_name}" "FAIL" "expected ${rules_path} to fail validation (rc=${rc})"
    fi
  fi
}

run_offline_checks() {
  resolve_kyverno
  echo "== Offline red-team verification (Kyverno CLI + pinned Falco container) =="
  echo "Kyverno CLI: ${KYVERNO_BIN}"

  run_kyverno_apply_case "red-team: unsigned image rejected" \
    "unsigned-image-pod.yaml" "verify-image-signatures" "deny"
  run_kyverno_apply_case "red-team: privileged pod rejected" \
    "privileged-pod.yaml" "disallow-privileged" "deny"
  run_kyverno_apply_case "red-team: :latest tag rejected" \
    "latest-tag-pod.yaml" "disallow-latest-tag" "deny"
  run_kyverno_apply_case "red-team: hostPath mount rejected" \
    "hostpath-pod.yaml" "disallow-hostpath" "deny"
  run_kyverno_apply_case "red-team: compliant pod accepted" \
    "compliant-pod.yaml" "all" "allow"

  run_kyverno_test_case "kyverno policy unit tests" "policies/tests"
  run_kyverno_test_case "kyverno sandboxing policy test" "sandboxing/tests"

  run_falco_case "falco: custom MCP rules validate" \
    "/rules/mcp-runtime-rules.yaml" "pass"
  run_falco_case "falco: invalid rule rejected" \
    "/rules/tests/invalid-rule.yaml" "fail"
}

run_live_kyverno_dry_run() {
  local check_name="$1"
  local fixture="$2"
  local expect="$3"
  local output=""
  local rc=0

  set +e
  output="$(kubectl apply --dry-run=server -f "${FIXTURES_DIR}/${fixture}" 2>&1)"
  rc=$?
  set -e

  if [[ "${expect}" == "deny" ]]; then
    if (( rc != 0 )) && grep -Eiq '(denied|admission webhook|validating policy|imagevalidatingpolicy|disallow-|verify-image-signatures)' <<< "${output}"; then
      record "${check_name}" "PASS" "server dry-run denied ${fixture}"
    else
      record "${check_name}" "FAIL" "expected admission denial for ${fixture} (rc=${rc})"
    fi
  else
    if (( rc == 0 )); then
      record "${check_name}" "PASS" "server dry-run accepted ${fixture}"
    else
      record "${check_name}" "FAIL" "expected compliant fixture accepted (rc=${rc})"
    fi
  fi
}

run_live_checks() {
  if ! command -v kubectl >/dev/null 2>&1; then
    echo "error: kubectl is required for --live mode" >&2
    exit 1
  fi
  if ! kubectl get --raw=/version >/dev/null 2>&1; then
    echo "error: kubectl cannot reach a cluster; configure kubeconfig for the target cluster first" >&2
    exit 1
  fi

  echo "== Live red-team verification (server-side dry-run + read-only checks) =="

  local out="" rc=0
  set +e
  out="$(kubectl get validatingpolicies.policies.kyverno.io disallow-latest-tag disallow-privileged disallow-hostpath --no-headers 2>&1 \
    && kubectl get imagevalidatingpolicies.policies.kyverno.io verify-image-signatures --no-headers 2>&1)"
  rc=$?
  set -e
  if (( rc == 0 )); then
    record "live: Kyverno policies present" "PASS" "3 ValidatingPolicy + 1 ImageValidatingPolicy"
  else
    record "live: Kyverno policies present" "FAIL" "missing Kyverno policy objects"
  fi

  set +e
  out="$(kubectl -n security get daemonset falco --no-headers 2>&1 \
    && kubectl -n security get configmap falco-mcp-runtime-rules --no-headers 2>&1)"
  rc=$?
  set -e
  if (( rc == 0 )); then
    record "live: Falco DaemonSet and rules ConfigMap" "PASS" "security/falco + security/falco-mcp-runtime-rules"
  else
    record "live: Falco DaemonSet and rules ConfigMap" "FAIL" "Falco DaemonSet or rules ConfigMap missing"
  fi

  set +e
  kubectl -n security get clustercompliancereports.aquasecurity.github.io eks-cis-1.4 >/dev/null 2>&1
  rc=$?
  set -e
  if (( rc == 0 )); then
    record "live: Trivy Operator EKS CIS report" "PASS" "security/clustercompliancereport eks-cis-1.4"
  else
    record "live: Trivy Operator EKS CIS report" "FAIL" "ClusterComplianceReport eks-cis-1.4 not found"
  fi

  set +e
  out="$(kubectl get runtimeclass gvisor -o jsonpath='{.handler}' 2>&1)"
  rc=$?
  set -e
  if (( rc == 0 )) && [[ "${out}" == "runsc" ]]; then
    record "live: gVisor RuntimeClass" "PASS" "runtimeclass/gvisor handler=runsc"
  else
    record "live: gVisor RuntimeClass" "FAIL" "runtimeclass/gvisor handler=runsc not found"
  fi

  run_live_kyverno_dry_run "live: unsigned image denied by webhook" "unsigned-image-pod.yaml" "deny"
  run_live_kyverno_dry_run "live: privileged pod denied by webhook" "privileged-pod.yaml" "deny"
  run_live_kyverno_dry_run "live: :latest tag denied by webhook" "latest-tag-pod.yaml" "deny"
  run_live_kyverno_dry_run "live: hostPath mount denied by webhook" "hostpath-pod.yaml" "deny"
  run_live_kyverno_dry_run "live: compliant pod accepted by webhook" "compliant-pod.yaml" "allow"

  local leftover=0
  local pod_name
  for pod_name in red-team-compliant red-team-unsigned-image red-team-privileged red-team-latest-tag red-team-hostpath; do
    if kubectl -n apps get pod "${pod_name}" >/dev/null 2>&1; then
      leftover=$((leftover + 1))
    fi
  done
  if (( leftover == 0 )); then
    record "live: zero leftover test objects" "PASS" "no red-team fixture pods persisted"
  else
    record "live: zero leftover test objects" "FAIL" "${leftover} red-team fixture pod(s) found in apps"
  fi
}

if [[ "${MODE}" == "live" ]]; then
  run_live_checks
else
  run_offline_checks
fi

if print_summary; then
  exit 0
else
  exit 1
fi
