#!/usr/bin/env bash
# Static validation for Project 4 Kyverno values and policy manifests.
# Renders Kyverno chart 3.10.0 with policies/kyverno-values.yaml and validates
# rendered resources plus repository policy manifests with strict kubeconform
# schemas and the pinned Datree CRDs-catalog commit.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HELM_VERSION="3.22.2"
KUBECONFORM_IMAGE="${KUBECONFORM_IMAGE:-ghcr.io/yannh/kubeconform:v0.8.0@sha256:faffaf43f95aa6425306e1ab8d6fcad72acb9049158f38e574c085ea1ec0f64e}"
CRD_CATALOG_SHA="6e41066928e40c53fca051e347546547ec96bb43"
KUBECONFORM_SCHEMA_URL="https://raw.githubusercontent.com/datreeio/CRDs-catalog/${CRD_CATALOG_SHA}/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json"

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
mkdir -p "${CHARTS_DIR}" "${RENDERED_DIR}"
chmod 755 "${WORK_DIR}" "${CHARTS_DIR}" "${RENDERED_DIR}"
trap 'rm -rf "${WORK_DIR}"' EXIT

run_kubeconform() {
  if [[ -n "${KUBECONFORM_BIN:-}" ]]; then
    "${KUBECONFORM_BIN}" "$@"
  else
    docker run --rm \
      -v "${REPO_ROOT}:${REPO_ROOT}:ro" \
      -v "${WORK_DIR}:${WORK_DIR}:ro" \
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

echo "==> Helm ${helm_version}"
echo "==> kubeconform $(run_kubeconform -v)"

CHART_TGZ="${CHARTS_DIR}/kyverno-3.10.0.tgz"
pull_chart "https://kyverno.github.io/kyverno kyverno 3.10.0" \
  helm pull kyverno --repo https://kyverno.github.io/kyverno --version 3.10.0 --destination "${CHARTS_DIR}"
if [[ ! -f "${CHART_TGZ}" ]]; then
  echo "error: expected chart archive not found: ${CHART_TGZ}" >&2
  exit 1
fi

echo "==> Helm lint: kyverno 3.10.0"
helm lint "${CHART_TGZ}" -f "${REPO_ROOT}/policies/kyverno-values.yaml"

echo "==> Helm template: kyverno 3.10.0 -> kyverno (security)"
RENDERED_CHART="${RENDERED_DIR}/kyverno.yaml"
helm template kyverno "${CHART_TGZ}" \
  --namespace security \
  --values "${REPO_ROOT}/policies/kyverno-values.yaml" \
  --include-crds \
  --skip-tests > "${RENDERED_CHART}"
echo "    rendered $(grep -c '^kind:' "${RENDERED_CHART}" || true) top-level resources"

KC_ARGS=(
  -strict
  -summary
  -kubernetes-version 1.36.0
  -skip CustomResourceDefinition
  -schema-location default
  -schema-location "${KUBECONFORM_SCHEMA_URL}"
)

echo "==> kubeconform: kyverno 3.10.0 (rendered)"
run_kubeconform "${KC_ARGS[@]}" "${RENDERED_CHART}"

RAW_MANIFESTS=()
while IFS= read -r manifest; do
  RAW_MANIFESTS+=("${manifest}")
done < <(
  find "${REPO_ROOT}/policies/cluster" "${REPO_ROOT}/policies/namespaces" -type f -name '*.yaml' | sort
)
RAW_MANIFESTS+=("${REPO_ROOT}/policies/tests/resources/pods.yaml")
RAW_MANIFESTS+=("${REPO_ROOT}/supply-chain/demo-app/kubernetes.yaml")

echo "==> kubeconform: raw policy and fixture manifests (${#RAW_MANIFESTS[@]} files)"
run_kubeconform "${KC_ARGS[@]}" "${RAW_MANIFESTS[@]}"
