#!/usr/bin/env bash
# Fail if Trivy detects any CRITICAL vulnerability in an image.
set -euo pipefail

if [[ $# -ne 1 ]]; then
  echo "usage: $0 <image-ref>" >&2
  exit 2
fi

image_ref="$1"

if ! command -v trivy >/dev/null 2>&1; then
  echo "error: trivy is required (pinned v0.77.0 in CI)" >&2
  exit 1
fi

trivy image --exit-code 1 --severity CRITICAL --no-progress "${image_ref}"
