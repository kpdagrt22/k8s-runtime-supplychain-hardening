#!/usr/bin/env bash
# Generate a Syft SPDX JSON SBOM for a local image reference.
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $0 <image-ref> [output-file]" >&2
  exit 2
fi

image_ref="$1"
output_file="${2:-sbom/demo-app.spdx.json}"

if ! command -v syft >/dev/null 2>&1; then
  echo "error: syft is required (pinned v1.58.0 in CI)" >&2
  exit 1
fi

mkdir -p "$(dirname "${output_file}")"
syft "${image_ref}" -o "spdx-json=${output_file}"
echo "SPDX SBOM written to ${output_file}"
