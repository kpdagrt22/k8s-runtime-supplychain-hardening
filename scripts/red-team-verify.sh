#!/usr/bin/env bash
# Reproducible red-team verification harness for Project 4.
#
# Offline mode (default, no cluster required):
#   - verifies pinned Kyverno CLI v1.20.0
#   - renders charts/workload-policies with the settings of this repository
#   - runs `kyverno apply` against red-team fixtures proving rejection of
#     unsigned images (ImageValidatingPolicy), privileged pods, :latest tags,
#     and hostPath mounts, plus acceptance of a compliant hardened pod and of
#     an image with a real signature
#   - runs Kyverno policy unit tests (policies + sandboxing)
#   - runs pinned Falco container `--validate` on custom rules (must pass) and
#     the negative fixture (must fail)
#   - prints a structured PASS/FAIL table and exits non-zero on any regression
#
# Live mode (`--live`, operator workstation with kubectl + kubeconfig):
#   - runs `kubectl apply --dry-run=server` on the red-team fixtures expecting
#     admission denial for the right reason and acceptance of the compliant
#     and the signed fixture (no cluster mutations)
#   - tries to add a debug container with a :latest and with an unsigned image
#     to a running pod in `apps`, also as a dry run
#   - performs read-only checks for Kyverno policies, Falco DaemonSet/ConfigMap,
#     Trivy Operator EKS CIS compliance report, gVisor RuntimeClass, and zero
#     leftover test objects.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
FIXTURES_DIR="${REPO_ROOT}/policies/tests/red-team"
FALCO_IMAGE="${FALCO_IMAGE:-falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e}"
MODE="offline"
# Git Bash on Windows would turn the API paths for `kubectl --raw` into file paths.
export MSYS2_ARG_CONV_EXCL="--raw="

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
  local reason="${5:-}"
  local output=""
  local rc=0

  set +e
  output="$("${KYVERNO_BIN}" apply "${REPO_ROOT}/policies/tests/rendered/policies.yaml" \
    --values-file "${REPO_ROOT}/policies/tests/values.yaml" \
    --resource "${FIXTURES_DIR}/${fixture}" 2>&1)"
  rc=$?
  set -e

  if [[ "${expect}" == "deny" ]]; then
    if (( rc != 0 )) && grep -q "^policy ${expected_policy} -> .* failed" <<< "${output}" \
      && grep -qF "${reason}" <<< "${output}"; then
      record "${check_name}" "PASS" "${expected_policy} rejected ${fixture}"
    else
      record "${check_name}" "FAIL" "expected ${expected_policy} to reject ${fixture} (rc=${rc})"
    fi
  else
    local policies
    policies="$(grep -cE '^kind: (Image)?ValidatingPolicy$' "${REPO_ROOT}/policies/tests/rendered/policies.yaml")"
    if (( rc == 0 )) && grep -q "pass: ${policies}, fail: 0, warn: 0, error: 0" <<< "${output}"; then
      record "${check_name}" "PASS" "all policies accepted ${fixture}"
    else
      record "${check_name}" "FAIL" "expected all policies to accept ${fixture} (rc=${rc})"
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
  bash "${REPO_ROOT}/scripts/test-policies.sh" --render-only
  echo "== Offline red-team verification (Kyverno CLI + pinned Falco container) =="
  echo "Kyverno CLI: ${KYVERNO_BIN}"

  run_kyverno_apply_case "red-team: unsigned image rejected" \
    "unsigned-image-pod.yaml" "verify-signatures-demo-app" "deny" "no signatures found"
  run_kyverno_apply_case "red-team: unsigned image in a volume rejected" \
    "image-volume-pod.yaml" "verify-signatures-demo-app" "deny" "no signatures found"
  run_kyverno_apply_case "red-team: image from another registry rejected" \
    "other-registry-pod.yaml" "allowed-registries" "deny"
  run_kyverno_apply_case "red-team: signed image accepted" \
    "signed-image-pod.yaml" "all" "allow"
  run_kyverno_apply_case "red-team: privileged pod rejected" \
    "privileged-pod.yaml" "disallow-privileged" "deny"
  run_kyverno_apply_case "red-team: :latest tag rejected" \
    "latest-tag-pod.yaml" "disallow-latest-tag" "deny"
  run_kyverno_apply_case "red-team: Deployment with :latest rejected" \
    "latest-tag-deployment.yaml" "disallow-latest-tag" "deny"
  run_kyverno_apply_case "red-team: hostPath mount rejected" \
    "hostpath-pod.yaml" "disallow-hostpath" "deny"
  run_kyverno_apply_case "red-team: compliant pod accepted" \
    "compliant-pod.yaml" "all" "allow"

  run_kyverno_test_case "kyverno policy unit tests" "policies/tests"
  run_kyverno_test_case "kyverno sandboxing policy test" "sandboxing/tests"

  run_falco_case "falco: rules validate" \
    "/rules/rules.yaml" "pass"
  run_falco_case "falco: invalid rule rejected" \
    "/rules/tests/invalid-rule.yaml" "fail"
}

run_live_kyverno_dry_run() {
  local check_name="$1"
  local fixture="$2"
  local expect="$3"
  local reason="${4:-}"
  local output=""
  local rc=0

  set +e
  output="$(kubectl apply --dry-run=server -f "${FIXTURES_DIR}/${fixture}" 2>&1)"
  rc=$?
  set -e

  if [[ "${expect}" == "deny" ]]; then
    if (( rc != 0 )) && grep -Eq "${reason}" <<< "${output}"; then
      record "${check_name}" "PASS" "server dry-run denied ${fixture}"
    else
      record "${check_name}" "FAIL" "expected admission denial for ${fixture} (rc=${rc})"
    fi
  else
    if (( rc == 0 )); then
      record "${check_name}" "PASS" "server dry-run accepted ${fixture}"
    else
      record "${check_name}" "FAIL" "expected ${fixture} to be accepted (rc=${rc})"
    fi
  fi
}

run_live_debug_container_dry_run() {
  local check_name="$1"
  local image="$2"
  local reason="$3"
  local pod=""
  local output=""
  local rc=0

  pod="$(kubectl -n apps get pods --field-selector=status.phase=Running \
    -o jsonpath='{.items[*].metadata.name}' 2>/dev/null | cut -d' ' -f1)"
  if [[ -z "${pod}" ]]; then
    record "${check_name}" "FAIL" "needs a running pod in apps"
    return
  fi

  # The same request as `kubectl debug`, which has no dry-run option.
  set +e
  output="$(kubectl replace \
    --raw="/api/v1/namespaces/apps/pods/${pod}/ephemeralcontainers?dryRun=All" -f - 2>&1 <<EOF
{
  "apiVersion": "v1",
  "kind": "Pod",
  "metadata": {"name": "${pod}", "namespace": "apps"},
  "spec": {"ephemeralContainers": [{
    "name": "red-team-debug",
    "image": "${image}",
    "securityContext": {
      "runAsNonRoot": true,
      "allowPrivilegeEscalation": false,
      "capabilities": {"drop": ["ALL"]},
      "seccompProfile": {"type": "RuntimeDefault"}
    }
  }]}
}
EOF
)"
  rc=$?
  set -e

  if (( rc != 0 )) && grep -Eq "${reason}" <<< "${output}"; then
    record "${check_name}" "PASS" "server dry-run denied it for pod ${pod}"
  else
    record "${check_name}" "FAIL" "expected admission denial for pod ${pod} (rc=${rc})"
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
  out="$(kubectl get validatingpolicies.policies.kyverno.io allowed-registries disallow-latest-tag disallow-privileged disallow-hostpath --no-headers 2>&1 \
    && kubectl get imagevalidatingpolicies.policies.kyverno.io verify-origin-gateway verify-signatures-demo-app --no-headers 2>&1)"
  rc=$?
  set -e
  if (( rc == 0 )); then
    record "live: Kyverno policies present" "PASS" "4 ValidatingPolicy + 2 ImageValidatingPolicy"
  else
    record "live: Kyverno policies present" "FAIL" "missing Kyverno policy objects"
  fi

  set +e
  out="$(kubectl -n security get daemonset falco --no-headers 2>&1 \
    && kubectl -n security get configmap falco-rules --no-headers 2>&1)"
  rc=$?
  set -e
  if (( rc == 0 )); then
    record "live: Falco DaemonSet and rules ConfigMap" "PASS" "security/falco + security/falco-rules"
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

  # Each denial must give the expected reason. A webhook that is down or too
  # slow also refuses the request, but that proves nothing. Pod Security comes
  # before Kyverno, so in a `restricted` namespace it answers for the
  # privileged and the hostPath pod.
  local by_kyverno="denied the request: Policy"
  local unsigned="${by_kyverno} verify-signatures-demo-app failed: .*no signatures found"
  local latest="${by_kyverno} disallow-latest-tag failed"
  run_live_kyverno_dry_run "live: unsigned image denied" "unsigned-image-pod.yaml" "deny" "${unsigned}"
  run_live_kyverno_dry_run "live: unsigned image in a volume denied" "image-volume-pod.yaml" "deny" "${unsigned}"
  run_live_kyverno_dry_run "live: image from another registry denied" "other-registry-pod.yaml" "deny" \
    "${by_kyverno} allowed-registries failed"
  run_live_kyverno_dry_run "live: signed image accepted" "signed-image-pod.yaml" "allow"
  run_live_kyverno_dry_run "live: privileged pod denied" "privileged-pod.yaml" "deny" \
    "${by_kyverno} disallow-privileged failed|violates PodSecurity .*privileged=true"
  run_live_kyverno_dry_run "live: :latest tag denied" "latest-tag-pod.yaml" "deny" "${latest}"
  run_live_kyverno_dry_run "live: Deployment with :latest denied" "latest-tag-deployment.yaml" "deny" "${latest}"
  run_live_kyverno_dry_run "live: hostPath mount denied" "hostpath-pod.yaml" "deny" \
    "${by_kyverno} disallow-hostpath failed|violates PodSecurity .*volume type \"hostPath\""
  run_live_kyverno_dry_run "live: compliant pod accepted" "compliant-pod.yaml" "allow"

  run_live_debug_container_dry_run "live: debug container with :latest denied" \
    "registry.k8s.io/pause:latest" "${latest}"
  run_live_debug_container_dry_run "live: unsigned debug container denied" \
    "$(sed -n 's/^ *image: //p' "${FIXTURES_DIR}/unsigned-image-pod.yaml")" "${unsigned}"

  local leftover=0
  local pod_name
  for pod_name in red-team-compliant red-team-signed-image red-team-unsigned-image red-team-privileged red-team-latest-tag red-team-hostpath red-team-image-volume red-team-other-registry; do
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
