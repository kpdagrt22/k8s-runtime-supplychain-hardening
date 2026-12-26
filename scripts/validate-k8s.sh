#!/usr/bin/env bash
# Static validation for Project 4 Helm values and Kubernetes manifests.
# Lints/templates Kyverno 3.10.0, Falco 9.2.2, and Trivy Operator 0.39.0 with
# repository values, then validates rendered charts and raw manifests using
# strict kubeconform schemas plus the pinned Datree CRDs-catalog commit.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELM_VERSION="3.22.2"
KUBECONFORM_IMAGE="${KUBECONFORM_IMAGE:-ghcr.io/yannh/kubeconform:v0.8.0@sha256:faffaf43f95aa6425306e1ab8d6fcad72acb9049158f38e574c085ea1ec0f64e}"
CRD_CATALOG_SHA="6e41066928e40c53fca051e347546547ec96bb43"
# GitHub limits downloads per address, which CI machines share. These are copies. The
# server sometimes answers 403 for a file that does not exist, which kubeconform takes
# as an error. So the template asks the right source: the first one for what is part of
# Kubernetes, the second one for all other groups.
KUBERNETES_GROUPS='"v1" "apps" "batch" "autoscaling" "policy" "networking.k8s.io" "rbac.authorization.k8s.io" "storage.k8s.io" "node.k8s.io" "scheduling.k8s.io" "coordination.k8s.io" "admissionregistration.k8s.io" "apiregistration.k8s.io"'
KUBECONFORM_SCHEMA_URL="https://cdn.jsdelivr.net/gh/{{if eq .Group ${KUBERNETES_GROUPS}}}yannh/kubernetes-json-schema@master/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}{{else}}datreeio/CRDs-catalog@${CRD_CATALOG_SHA}/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}{{end}}.json"

if ! command -v helm >/dev/null 2>&1; then
  echo "error: helm ${HELM_VERSION} is required in PATH" >&2
  exit 1
fi

helm_version="$(helm version --short | sed -E 's/^v([^+]+).*/\1/')"
if [[ "${helm_version}" != "${HELM_VERSION}" ]]; then
  echo "error: helm ${HELM_VERSION} is required, found ${helm_version}" >&2
  exit 1
fi

if [[ -z "${KUBECONFORM_BIN:-}" ]] && ! command -v docker >/dev/null 2>&1; then
  echo "error: docker is required for the pinned kubeconform image (or set KUBECONFORM_BIN)" >&2
  exit 1
fi

WORK_ROOT="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
WORK_DIR="$(mktemp -d "${WORK_ROOT}/validate-k8s.XXXXXX")"
CHARTS_DIR="${WORK_DIR}/charts"
RENDERED_DIR="${WORK_DIR}/rendered"
SCHEMAS_DIR="${WORK_DIR}/schemas" # each one is downloaded only once
mkdir -p "${CHARTS_DIR}" "${RENDERED_DIR}" "${SCHEMAS_DIR}"
chmod 755 "${WORK_DIR}" "${CHARTS_DIR}" "${RENDERED_DIR}"
chmod 777 "${SCHEMAS_DIR}"
trap 'rm -rf "${WORK_DIR}"' EXIT

run_kubeconform() {
  if [[ -n "${KUBECONFORM_BIN:-}" ]]; then
    "${KUBECONFORM_BIN}" "$@"
  else
    docker run --rm \
      -v "${REPO_ROOT}:${REPO_ROOT}:ro" \
      -v "${WORK_DIR}:${WORK_DIR}:ro" \
      -v "${SCHEMAS_DIR}:${SCHEMAS_DIR}" \
      -w "${REPO_ROOT}" \
      "${KUBECONFORM_IMAGE}" "$@"
  fi
}

pull_chart() {
  local description="$1"
  shift
  local attempt=1
  local max_attempts=6
  local output
  while true; do
    if output="$("$@" 2>&1)"; then
      return 0
    fi
    if (( attempt >= max_attempts )); then
      echo "error: helm pull failed after ${max_attempts} attempts for ${description}:" >&2
      printf '%s\n' "${output}" >&2
      return 1
    fi
    echo "warning: helm pull failed (attempt ${attempt}/${max_attempts}) for ${description}; retrying in $((attempt * 10))s" >&2
    sleep $((attempt * 10))
    attempt=$((attempt + 1))
  done
}

# label|release|chart|repo|version|namespace|values-file
CHARTS=(
  "kyverno|kyverno|kyverno|https://kyverno.github.io/kyverno|3.10.0|security|policies/kyverno-values.yaml"
  "falco|falco|falco|https://falcosecurity.github.io/charts|9.2.2|security|falco-rules/values.yaml"
  "trivy-operator|trivy-operator|trivy-operator|https://aquasecurity.github.io/helm-charts|0.39.0|security|benchmarks/trivy-operator-values.yaml"
)

echo "==> Helm ${helm_version}"
echo "==> kubeconform $(run_kubeconform -v)"

for spec in "${CHARTS[@]}"; do
  IFS='|' read -r label release chart repo version namespace values_file <<< "${spec}"
  chart_tgz="${CHARTS_DIR}/${chart}-${version}.tgz"

  if [[ ! -f "${chart_tgz}" ]]; then
    pull_chart "${repo}/${chart} ${version}" \
      helm pull "${chart}" --repo "${repo}" --version "${version}" --destination "${CHARTS_DIR}"
  fi
  if [[ ! -f "${chart_tgz}" ]]; then
    echo "error: expected chart archive not found: ${chart_tgz}" >&2
    exit 1
  fi

  echo "==> Helm lint: ${label} ${version}"
  helm lint "${chart_tgz}" -f "${REPO_ROOT}/${values_file}"

  echo "==> Helm template: ${label} ${version} -> ${release} (${namespace})"
  rendered_file="${RENDERED_DIR}/${label}.yaml"
  helm template "${release}" "${chart_tgz}" \
    --namespace "${namespace}" \
    --values "${REPO_ROOT}/${values_file}" \
    --include-crds \
    --skip-tests > "${rendered_file}"
  echo "    rendered $(grep -c '^kind:' "${rendered_file}" || true) top-level resources"
done

KC_ARGS=(
  -strict
  -summary
  -kubernetes-version 1.36.0
  -skip CustomResourceDefinition
  -cache "${SCHEMAS_DIR}"
  -schema-location "${KUBECONFORM_SCHEMA_URL}"
)

for spec in "${CHARTS[@]}"; do
  IFS='|' read -r label _ _ _ _ _ _ <<< "${spec}"
  echo "==> kubeconform: ${label}"
  run_kubeconform "${KC_ARGS[@]}" "${RENDERED_DIR}/${label}.yaml"
done

echo "==> Helm lint: charts/workload-policies"
helm lint --strict "${REPO_ROOT}/charts/workload-policies"
for name in policies/workload-policies-values.yaml tests/cluster/other-team-values.yaml tests/cluster/exceptions.yaml; do
  echo "==> kubeconform: charts/workload-policies with ${name}"
  rendered_file="${RENDERED_DIR}/workload-policies.yaml"
  helm template workload-policies "${REPO_ROOT}/charts/workload-policies" \
    --namespace security --values "${REPO_ROOT}/${name}" > "${rendered_file}"
  run_kubeconform "${KC_ARGS[@]}" "${rendered_file}"
done

RAW_MANIFESTS=()
while IFS= read -r manifest; do
  RAW_MANIFESTS+=("${manifest}")
done < <(
  find \
    "${REPO_ROOT}/policies/namespaces" \
    "${REPO_ROOT}/sandboxing" \
    "${REPO_ROOT}/benchmarks" \
    -maxdepth 1 -type f -name '*.yaml' \
    ! -name 'nodeadm-drop-in.yaml' \
    ! -name 'trivy-operator-values.yaml' \
    | sort
)
RAW_MANIFESTS+=(
  "${REPO_ROOT}/policies/tests/resources/pods.yaml"
  "${REPO_ROOT}/policies/tests/resources/controllers.yaml"
  "${REPO_ROOT}/supply-chain/demo-app/kubernetes.yaml"
)

echo "==> kubeconform: raw policy, sandbox, benchmark, and fixture manifests (${#RAW_MANIFESTS[@]} files)"
run_kubeconform "${KC_ARGS[@]}" "${RAW_MANIFESTS[@]}"
