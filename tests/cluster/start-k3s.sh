#!/usr/bin/env bash
# Turns this Linux machine into a one-node Kubernetes cluster with gVisor. For CI
# and throwaway virtual machines only: it installs programs and needs root.
# Then run tests/cluster/run.sh.
#
# With K8S_MINOR, for example v1.37, it takes the newest version of that line.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
K3S_VERSION="v1.36.8+k3s1" # the same Kubernetes minor version as the EKS cluster
K3S_SHA256="6f549a6b19f92a3626de9490ac63ae5286504e42de05aca58de85a7d95ac0ae8"
if [[ -n "${K8S_MINOR:-}" ]]; then
  release="$(curl -fsS --retry 5 -o /dev/null -w '%{redirect_url}' \
    "https://update.k3s.io/v1-release/channels/${K8S_MINOR}")"
  K3S_VERSION="${release##*/}"
  K3S_SHA256="$(curl -fsSL --retry 5 \
    "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION/+/%2B}/sha256sum-amd64.txt" |
    awk '$2 == "k3s" { print $1 }')"
  echo "Newest version of ${K8S_MINOR}: ${K3S_VERSION}"
fi
CONTAINERD_DIR="/var/lib/rancher/k3s/agent/etc/containerd"
export KUBECONFIG="/etc/rancher/k3s/k3s.yaml"

if [[ "$(id -u)" -ne 0 ]]; then
  echo "error: start-k3s.sh must run as root" >&2
  exit 1
fi

# The installer and the runtime setting for EKS nodes, as they are in the repository.
bash "${REPO_ROOT}/sandboxing/eks-al2023/install-gvisor.sh"
mkdir -p "${CONTAINERD_DIR}"
{
  echo '{{ template "base" . }}'
  echo
  sed -n '/runtimes\.runsc\]/,$p' "${REPO_ROOT}/sandboxing/eks-al2023/containerd-gvisor.toml"
} > "${CONTAINERD_DIR}/config-v3.toml.tmpl"

# Docker Hub limits downloads per address, and CI machines share addresses. k3s
# falls back to Docker Hub for images that the mirror does not have.
mkdir -p /etc/rancher/k3s
cat > /etc/rancher/k3s/registries.yaml <<'EOF'
mirrors:
  docker.io:
    endpoint:
      - https://mirror.gcr.io
EOF

# A stand-in for the AWS metadata service, on this machine only.
ip address replace 169.254.169.254/32 dev lo
systemd-run --quiet --unit fake-metadata -p DynamicUser=yes \
  -p AmbientCapabilities=CAP_NET_BIND_SERVICE \
  python3 -m http.server 80 --bind 169.254.169.254 --directory /var/empty

curl -fsSL --retry 5 --retry-all-errors -o /usr/local/bin/k3s \
  "https://github.com/k3s-io/k3s/releases/download/${K3S_VERSION/+/%2B}/k3s"
echo "${K3S_SHA256}  /usr/local/bin/k3s" | sha256sum -c -
chmod 755 /usr/local/bin/k3s
systemd-run --quiet --unit k3s --service-type notify \
  -p Delegate=yes -p KillMode=process -p TasksMax=infinity -p TimeoutStartSec=180 \
  /usr/local/bin/k3s server --write-kubeconfig-mode 644 \
  --disable traefik,servicelb,metrics-server,local-storage

for _ in $(seq 1 60); do
  if k3s kubectl wait --for=condition=Ready node --all --timeout=5s >/dev/null 2>&1; then
    k3s kubectl get nodes -o wide
    exit 0
  fi
  sleep 2
done
echo "error: the node did not become ready" >&2
exit 1
