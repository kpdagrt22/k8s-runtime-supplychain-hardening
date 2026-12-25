#!/usr/bin/env bash
# Installs the components on a cluster as the README describes, attacks it, and
# checks that every attack is refused or raises an alert.
#
# Only for an empty throwaway cluster, such as the one from start-k3s.sh. The
# nodes need gVisor, and something must listen on 169.254.169.254:80.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

for namespace in security apps mcp-sandboxed; do
  if kubectl get namespace "${namespace}" >/dev/null 2>&1; then
    echo "error: namespace ${namespace} already exists; use an empty throwaway cluster" >&2
    exit 1
  fi
done

step() { echo; echo "==> $*"; }

step "Install Kyverno and the policies"
kubectl apply -f benchmarks/security-namespace.yaml
helm repo add kyverno https://kyverno.github.io/kyverno >/dev/null
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 \
  --namespace security --values policies/kyverno-values.yaml \
  --wait --timeout 5m >/dev/null
kubectl apply -f policies/namespaces/restricted-baseline.yaml
kubectl apply -f policies/cluster/

step "Install Falco and the rules"
kubectl -n security create configmap falco-mcp-runtime-rules \
  --from-file=mcp-runtime-rules.yaml=falco-rules/mcp-runtime-rules.yaml \
  --dry-run=client -o yaml | kubectl apply -f -
helm repo add falcosecurity https://falcosecurity.github.io/charts >/dev/null
helm upgrade --install falco falcosecurity/falco --version 9.2.2 \
  --namespace security --values falco-rules/values.yaml \
  --wait --timeout 5m >/dev/null

step "Install Trivy Operator"
helm repo add aqua https://aquasecurity.github.io/helm-charts >/dev/null
helm upgrade --install trivy-operator aqua/trivy-operator --version 0.39.0 \
  --namespace security --values benchmarks/trivy-operator-values.yaml \
  --wait --timeout 5m >/dev/null

step "Start the workloads"
kubectl create namespace apps # as in the EKS repository
kubectl label namespace apps pod-security.kubernetes.io/enforce=restricted
kubectl apply -f sandboxing/runtimeclass-gvisor.yaml
kubectl apply -f sandboxing/networkpolicy.yaml
kubectl apply -f sandboxing/mcp-agent-pod.yaml
kubectl apply -f tests/cluster/pods.yaml
kubectl -n apps wait --for=condition=Ready pod --all --timeout=3m
kubectl -n mcp-sandboxed wait --for=condition=Ready pod --all --timeout=3m

step "Attack the admission policies"
bash scripts/red-team-verify.sh --live && admission=0 || admission=1

failed=0
check() { # description, command...
  if "${@:2}"; then
    echo "PASS  $1"
  else
    echo "FAIL  $1"
    failed=$((failed + 1))
  fi
}
in_gateway() { kubectl -n apps exec gateway -- "$@"; }
in_agent() { kubectl -n mcp-sandboxed exec agent -- "$@"; }
connects() { # in_gateway or in_agent, address, port
  "$1" python3 -c '
import socket, sys
socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=5)' "$2" "$3" 2>/dev/null
}
not() { ! "$@"; }

step "Attack from inside the sandbox"
gateway_ip="$(kubectl -n apps get pod gateway -o jsonpath='{.status.podIP}')"
agent_ip="$(kubectl -n mcp-sandboxed get pod agent -o jsonpath='{.status.podIP}')"
api_ip="$(kubectl get service kubernetes -o jsonpath='{.spec.clusterIP}')"
node_kernel="$(in_gateway uname -r)"
agent_kernel="$(in_agent uname -r)"
echo "Linux version: ${node_kernel} on the node, ${agent_kernel} in the sandbox"
check "the agent does not run on the kernel of the node" test "${agent_kernel}" != "${node_kernel}"
# The same targets from a pod without a network policy. Without this, a target
# that is down would look like one that is blocked.
check "without a policy, the metadata service can be reached" connects in_gateway 169.254.169.254 80
check "without a policy, the Kubernetes API can be reached" connects in_gateway "${api_ip}" 443
check "the agent reaches the gateway" connects in_agent "${gateway_ip}" 8080
check "the agent can look up names" in_agent python3 -c \
  'import socket; socket.gethostbyname("kubernetes.default.svc.cluster.local")'
check "the agent cannot reach the metadata service" not connects in_agent 169.254.169.254 80
check "the agent cannot reach the Kubernetes API" not connects in_agent "${api_ip}" 443
check "another pod cannot reach the agent" not connects in_gateway "${agent_ip}" 8080

step "Attack from inside the gateway"
in_gateway sh -c 'cat /var/run/secrets/kubernetes.io/serviceaccount/token >/dev/null'
in_gateway cat /run/secrets/kubernetes.io/serviceaccount/namespace >/dev/null
ALERTS=(
  "Falco reports the shell|Unexpected shell spawned in gateway container .*container=gateway .*command=sh -c"
  "Falco reports the read of the service account token|Sensitive secret file read .*container=gateway file=/var/run/secrets/kubernetes.io/serviceaccount/token"
  "Falco reports the same read through /run|Sensitive secret file read .*container=gateway file=/run/secrets/kubernetes.io/serviceaccount/namespace"
  "Falco reports the connection to the metadata service|AWS IMDS .*container=gateway .*addr=169.254.169.254:80"
)
falco_log="$(mktemp)"
trap 'rm -f "${falco_log}"' EXIT
for _ in $(seq 1 15); do
  kubectl -n security logs daemonset/falco -c falco > "${falco_log}"
  missing=0
  for alert in "${ALERTS[@]}"; do
    grep -Eq "${alert#*|}" "${falco_log}" || missing=1
  done
  if (( missing == 0 )); then
    break
  fi
  sleep 2
done
for alert in "${ALERTS[@]}"; do
  check "${alert%%|*}" grep -Eq "${alert#*|}" "${falco_log}"
done

if (( failed > 0 || admission > 0 )); then
  step "Falco output"
  tail -30 "${falco_log}"
  exit 1
fi
