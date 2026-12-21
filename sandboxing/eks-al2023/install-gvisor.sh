#!/usr/bin/env bash
# Install pinned gVisor release-20261221.0 artifacts on an EKS AL2023 node and
# register the containerd 2.x runsc runtime handler through a nodeadm drop-in.
#
# Intended to run as root from EC2 user data on a new AL2023 node before
# nodeadm-run starts containerd/kubelet. Do NOT run `nodeadm init`, restart
# kubelet, or restart containerd from this script.
set -euo pipefail

GVISOR_VERSION="release-20261221.0"
GVISOR_SHA256_BZ2="e05d5b63a6625fe8305818deda245d67e86b4e6a449bb874c24856783c022fc1"
GVISOR_SHA256_ZSTD="185384be9823a7e01ed550149468e0ebdb280be48da710101b4559ff936088d4"
RELEASE_BASE_URL="${GVISOR_RELEASE_BASE_URL:-https://github.com/google/gvisor/releases/download/${GVISOR_VERSION}}"
INSTALL_DIR="/usr/local/bin"
NODEADM_DROPIN_DIR="/etc/eks/nodeadm.d"
NODEADM_DROPIN_FILE="${NODEADM_DROPIN_DIR}/99-gvisor.yaml"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "error: install-gvisor.sh must run as root" >&2
  exit 1
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "${work_dir}"' EXIT

asset=""
expected_sha=""
if command -v zstd >/dev/null 2>&1; then
  asset="gvisor-x86_64.tar.zstd"
  expected_sha="${GVISOR_SHA256_ZSTD}"
elif command -v bzip2 >/dev/null 2>&1; then
  asset="gvisor-x86_64.tar.bz2"
  expected_sha="${GVISOR_SHA256_BZ2}"
else
  echo "error: zstd or bzip2 is required to unpack the gVisor release" >&2
  exit 1
fi

echo "==> Downloading gVisor ${GVISOR_VERSION} (${asset})"
curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors \
  -o "${work_dir}/${asset}" "${RELEASE_BASE_URL}/${asset}"

echo "==> Verifying SHA256"
actual_sha="$(sha256sum "${work_dir}/${asset}" | awk '{print $1}')"
if [[ "${actual_sha}" != "${expected_sha}" ]]; then
  echo "error: SHA256 mismatch for ${asset}: expected ${expected_sha}, got ${actual_sha}" >&2
  exit 1
fi

echo "==> Extracting runsc, containerd-shim-runsc-v1, and gvisor-bin"
mkdir -p "${work_dir}/staging"
case "${asset}" in
  *.tar.zstd)
    tar --zstd -xf "${work_dir}/${asset}" -C "${work_dir}/staging"
    ;;
  *.tar.bz2)
    tar -xjf "${work_dir}/${asset}" -C "${work_dir}/staging"
    ;;
esac

for required in runsc containerd-shim-runsc-v1 gvisor-bin; do
  if [[ ! -e "${work_dir}/staging/${required}" ]]; then
    echo "error: gVisor archive is missing ${required}" >&2
    exit 1
  fi
done

install -d -m 0755 "${INSTALL_DIR}"
install -m 0755 "${work_dir}/staging/runsc" "${INSTALL_DIR}/runsc"
install -m 0755 "${work_dir}/staging/containerd-shim-runsc-v1" "${INSTALL_DIR}/containerd-shim-runsc-v1"
rm -rf "${INSTALL_DIR}/gvisor-bin"
cp -a "${work_dir}/staging/gvisor-bin" "${INSTALL_DIR}/gvisor-bin"
chmod -R a+rX "${INSTALL_DIR}/gvisor-bin"

echo "==> Writing nodeadm containerd drop-in ${NODEADM_DROPIN_FILE}"
install -d -m 0755 "${NODEADM_DROPIN_DIR}"
cat > "${NODEADM_DROPIN_FILE}" <<'EOF'
apiVersion: node.eks.aws/v1alpha1
kind: NodeConfig
spec:
  containerd:
    config: |
      version = 3

      [plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runc]
        runtime_type = "io.containerd.runc.v2"

      [plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runsc]
        runtime_type = "io.containerd.runsc.v1"
EOF

echo "gVisor ${GVISOR_VERSION} installed; nodeadm-run will merge the drop-in and start containerd."
