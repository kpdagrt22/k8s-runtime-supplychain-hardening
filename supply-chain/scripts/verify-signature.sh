#!/usr/bin/env bash
# Verify a keyless Cosign signature with strict GitHub Actions OIDC identity
# and Rekor transparency log verification.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $0 <image-ref> [certificate-identity]" >&2
  exit 2
fi

image_ref="$1"
identity="${2:-https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/.github/workflows/supply-chain.yml@refs/heads/main}"

if ! command -v cosign >/dev/null 2>&1; then
  echo "error: cosign is required (pinned v3.1.7 in CI)" >&2
  exit 1
fi

cosign verify \
  --certificate-identity "${identity}" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com" \
  --rekor-threshold 1 \
  "${image_ref}"
