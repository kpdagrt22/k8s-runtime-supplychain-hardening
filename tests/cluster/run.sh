#!/usr/bin/env bash
# Installs the components on a cluster as the README describes, attacks it, and
# checks that every attack is refused or raises an alert.
#
# Only for an empty throwaway cluster, such as the one from start-k3s.sh. The
# nodes need gVisor, and something must listen on 169.254.169.254:80.
#
# With KYVERNO_CHART=newest, it takes the newest release of Kyverno.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/../.."

for namespace in security apps mcp-sandboxed other-team legacy; do
  if kubectl get namespace "${namespace}" >/dev/null 2>&1; then
    echo "error: namespace ${namespace} already exists; use an empty throwaway cluster" >&2
    exit 1
  fi
done

step() { echo; echo "==> $*"; }

failed=0
check() { # description, command...
  if "${@:2}"; then
    echo "PASS  $1"
  else
    echo "FAIL  $1"
    failed=$((failed + 1))
  fi
}
not() { ! "$@"; }
starts() { # namespace, image; asks the cluster without starting anything
  kubectl -n "$1" run probe --image="$2" --dry-run=server >/dev/null
}
refused() { # policy, command...; the policy must be the reason, not an error
  local output
  if output="$("${@:2}" 2>&1)"; then
    return 1
  fi
  grep -q "Policy $1 failed" <<< "${output}" || { echo "${output}"; return 1; }
}
within_a_minute() { # command...
  for _ in $(seq 1 30); do
    if "$@" >/dev/null; then
      return 0
    fi
    sleep 2
  done
  return 1
}

policies_ready() {
  kubectl wait validatingpolicies.policies.kyverno.io,imagevalidatingpolicies.policies.kyverno.io \
    --all --for=jsonpath='{.status.conditionStatus.ready}'=true --timeout=2m
}

step "Start workloads that break the rules"
kubectl create namespace apps # as in the EKS repository
kubectl label namespace apps pod-security.kubernetes.io/enforce=restricted
kubectl apply -f tests/cluster/old-workload.yaml
# A new namespace gets its service account after a moment. A pod needs it.
within_a_minute kubectl apply -f tests/cluster/legacy.yaml
kubectl -n apps rollout status deployment/old --timeout=3m
kubectl -n legacy wait --for=condition=Ready pod --all --timeout=3m

step "Install Kyverno and the policies"
kubectl apply -f benchmarks/security-namespace.yaml
helm repo add kyverno https://kyverno.github.io/kyverno >/dev/null
kyverno_version=(--version "${KYVERNO_CHART:-3.10.0}")
if [[ "${KYVERNO_CHART:-}" == newest ]]; then
  kyverno_version=()
fi
helm upgrade --install kyverno kyverno/kyverno "${kyverno_version[@]}" \
  --namespace security --values policies/kyverno-values.yaml \
  --wait --timeout 5m >/dev/null
kubectl apply -f policies/namespaces/restricted-baseline.yaml
# The same settings as later, but for one more namespace and without blocking.
helm upgrade --install workload-policies charts/workload-policies \
  --namespace security --values policies/workload-policies-values.yaml \
  --values tests/cluster/values.yaml \
  --set 'namespaces={apps,mcp-sandboxed,legacy}' --set mode=report
policies_ready
kubectl version | grep Server
helm list --namespace security --filter kyverno

step "See what would break"
check "nothing is refused yet" starts legacy mirror.gcr.io/library/busybox
what_would_break() {
  for _ in $(seq 1 30); do
    status=0
    bash scripts/what-would-break.sh --owner-label team > /tmp/would-break.txt 2>&1 || status=$?
    if (( status != 2 )); then # 2: not everything was checked yet
      break
    fi
    sleep 5
  done
  cat /tmp/would-break.txt
  bash scripts/what-would-break.sh --json > /tmp/would-break.json || true
  diff tests/cluster/would-break.txt \
    <(jq -r '.wouldBreak[] | "\(.namespace) \(.workload) \(.pods) \(.policy)"' /tmp/would-break.json)
}
check "the list has each of them, and nothing else" what_would_break

step "Block, and restart everything"
helm upgrade workload-policies charts/workload-policies \
  --namespace security --values policies/workload-policies-values.yaml \
  --values tests/cluster/values.yaml \
  --set 'namespaces={apps,mcp-sandboxed,legacy}' >/dev/null
check "a pod that breaks a rule is refused" \
  within_a_minute refused disallow-latest-tag starts legacy registry.k8s.io/pause
check "a pod with an image from another registry is refused" \
  within_a_minute refused allowed-registries starts legacy mirror.gcr.io/library/busybox:1.37
check "a pod without a signature is refused" \
  within_a_minute refused verify-signatures-demo-app starts legacy \
  "$(kubectl -n legacy get deployment unsigned -o jsonpath='{.spec.template.spec.containers[0].image}')"
check "a released image with a record of its build is accepted" \
  within_a_minute starts legacy ghcr.io/kpdagrt22/mcp-oauth21-security-gateway:0.3.0
# A part of the same image. Only the whole one has a record.
check "an image without such a record is refused" \
  within_a_minute refused verify-origin-gateway starts legacy \
  ghcr.io/kpdagrt22/mcp-oauth21-security-gateway@sha256:ac86a4d36d1446fcb74e6d5982a8c7260e86f13846e1506a5cb19a11a3b75641
check "the list is still the same" what_would_break
kubectl -n legacy delete pod --all
kubectl -n legacy rollout status deployment/good --timeout=2m
sleep 20 # time for the others to come back, which they must not
check "only the workload that was not on the list came back" \
  test "$(kubectl -n legacy get pods -o jsonpath='{.items[*].metadata.labels.app}')" = good

step "Make exceptions that run out"
end=$(($(date +%s) + 75))
helm upgrade workload-policies charts/workload-policies \
  --namespace security --values policies/workload-policies-values.yaml \
  --values tests/cluster/values.yaml --values tests/cluster/exceptions.yaml \
  --set 'namespaces={apps,mcp-sandboxed,legacy}' \
  --set "exceptions[1].until=$(date -u -d "@${end}" +%FT%TZ)" | grep '^Exception'
restart() { kubectl -n legacy rollout restart "$1" && kubectl -n legacy rollout status "$1" --timeout=1m; }
check "a workload with an exception starts again" within_a_minute restart daemonset/node-files
check "another one too" within_a_minute restart deployment/other-registry
# Asks the cluster to change the image, without changing it.
change() { kubectl -n legacy set image "$1" app="$2" --dry-run=server; }
check "one without an exception cannot get another bad image" refused disallow-latest-tag \
  change deployment/latest registry.k8s.io/pause
check "one with an exception can" change deployment/other-registry mirror.gcr.io/library/busybox:1.36
check "an exception is only for its workload" refused allowed-registries \
  starts legacy mirror.gcr.io/library/busybox:1.37
bash scripts/what-would-break.sh --namespace legacy || true
exceptions() {
  bash scripts/what-would-break.sh --json 2>/dev/null | jq -r '.exceptions[] | "\(.workload) \(.policy) \(.owner)"'
}
check "the list shows both exceptions" test "$(exceptions | sort | paste -sd,)" = \
  "DaemonSet/node-files disallow-hostpath storage,Deployment/other-registry allowed-registries catalog"
# Kyverno looks once a minute for exceptions that have ended.
sleep $((end + 30 - $(date +%s)))
check "after its end, an exception does not work any more" within_a_minute \
  refused allowed-registries change deployment/other-registry mirror.gcr.io/library/busybox:1.36
kubectl -n legacy delete pod --selector app=other-registry --grace-period=1
sleep 10
check "and the pods of that workload do not come back" \
  test -z "$(kubectl -n legacy get pods --selector app=other-registry --output name)"
check "the other one still does" restart daemonset/node-files
kubectl delete namespace legacy

step "Install Falco and the rules"
kubectl apply -f tests/cluster/chat.yaml # receives the alerts in place of Slack
kubectl -n security create secret generic falco-alerts \
  --from-literal=SLACK_WEBHOOKURL=http://chat.security:8080/webhook
helm repo add falcosecurity https://falcosecurity.github.io/charts >/dev/null
helm upgrade --install falco falcosecurity/falco --version 9.2.2 \
  --namespace security --values falco-rules/values.yaml \
  --values falco-rules/alerts-slack.yaml \
  --set-file 'customRules.rules\.yaml=falco-rules/rules.yaml' \
  --wait --timeout 5m >/dev/null

step "Install Trivy Operator"
helm repo add aqua https://aquasecurity.github.io/helm-charts >/dev/null
helm upgrade --install trivy-operator aqua/trivy-operator --version 0.39.0 \
  --namespace security --values benchmarks/trivy-operator-values.yaml \
  --wait --timeout 5m >/dev/null

step "Start the workloads"
kubectl apply -f sandboxing/runtimeclass-gvisor.yaml
kubectl apply -f sandboxing/networkpolicy.yaml
kubectl apply -f sandboxing/mcp-agent-pod.yaml
kubectl apply -f tests/cluster/pods.yaml
kubectl -n apps wait --for=condition=Ready pod --all --timeout=3m
kubectl -n mcp-sandboxed wait --for=condition=Ready pod --all --timeout=3m

step "Attack the admission policies"
bash scripts/red-team-verify.sh --live && admission=0 || admission=1

in_gateway() { kubectl -n apps exec gateway -- "$@"; }
in_shop() { kubectl -n apps exec shop -- "$@"; }
in_agent() { kubectl -n mcp-sandboxed exec agent -- "$@"; }
connects() { # in_gateway, in_shop or in_agent, address, port
  "$1" python3 -c '
import socket, sys
socket.create_connection((sys.argv[1], int(sys.argv[2])), timeout=5)' "$2" "$3" 2>/dev/null
}
step "Work with what was there before the policies"
old_pods() {
  kubectl -n apps get pods --selector app.kubernetes.io/name=old --no-headers \
    --field-selector=status.phase=Running | grep -vc Terminating
}
check "it is still running" test "$(old_pods)" = 2
debug_old_pod() { # image
  kubectl -n apps debug "$(kubectl -n apps get pods --selector app.kubernetes.io/name=old \
    --output name | head -1)" --image="$1" --profile=restricted
}
check "it can be debugged" debug_old_pod registry.k8s.io/pause:3.10
check "but not with any image" refused allowed-registries debug_old_pod busybox:1.37
kubectl -n apps scale deployment/old --replicas=1
kubectl -n apps wait deployment/old --for=jsonpath='{.status.replicas}'=1 --timeout=1m
check "it can be scaled down" test "$(old_pods)" = 1
check "it can get new labels, for example from Helm or Argo CD" \
  kubectl -n apps label deployment/old checked=yes
kubectl -n apps set image deployment/old app=registry.k8s.io/pause:3.10
check "it can be repaired" kubectl -n apps rollout status deployment/old --timeout=2m
check "the repair cannot be undone" refused disallow-latest-tag \
  kubectl -n apps set image deployment/old app=registry.k8s.io/pause:latest

step "Give another team its own policies"
kubectl create namespace other-team
kubectl label namespace other-team team=other
helm upgrade --install other-team-policies charts/workload-policies \
  --namespace security --values tests/cluster/other-team-values.yaml
policies_ready
check "an image signed with the right key is accepted" \
  starts other-team ghcr.io/kyverno/test-verify-image:signed
check "an image signed with another key is refused" refused verify-signatures-with-key-other-team \
  starts other-team ghcr.io/kyverno/test-verify-image:signed-by-someone-else
check "an image signed by the Kubernetes project is accepted" \
  starts other-team registry.k8s.io/pause:3.10
check "one from before they signed is refused" refused verify-signatures-kubernetes-other-team \
  starts other-team registry.k8s.io/pause:3.1
check "the other rules apply there too" refused disallow-latest-tag-other-team \
  starts other-team nginx
check "a namespace that nobody selected is not checked" starts default registry.k8s.io/pause:3.1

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

step "Attack from inside two workloads"
# An attacker with access to the cluster adds a container with a shell to a pod.
kubectl -n apps debug gateway --container=debugger --profile=restricted --stdin --tty \
  --image="$(kubectl -n apps get pod gateway -o jsonpath='{.spec.containers[0].image}')" -- sh </dev/null || true
ALERTS=(
  "Falco reports the shell in a debug container|Shell in a container .namespace=apps pod=gateway container=debugger .*command=sh"
)
for attack in "gateway gateway" "shop web"; do
  read -r pod container <<< "${attack}"
  "in_${pod}" sh -c 'cat /var/run/secrets/kubernetes.io/serviceaccount/token >/dev/null'
  "in_${pod}" cat /run/secrets/kubernetes.io/serviceaccount/namespace /proc/self/environ >/dev/null
  connects "in_${pod}" 169.254.169.254 80 || true
  who="namespace=apps pod=${pod} container=${container} .*"
  ALERTS+=(
    "Falco reports the shell in ${pod}|Shell in a container .${who}command=sh -c cat"
    "Falco reports the read of the token in ${pod}|Read of a secret in a container .${who}file=/var/run/secrets/kubernetes.io/serviceaccount/token"
    "Falco reports the same read through /run in ${pod}|Read of a secret in a container .${who}file=/run/secrets/kubernetes.io/serviceaccount/namespace"
    "Falco reports the read of the environment in ${pod}|Read of a secret in a container .${who}file=/proc/self/environ"
    "Falco reports the call to the metadata service from ${pod}|cloud metadata service .${who}addr=169.254.169.254:80"
  )
done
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
chat_has() { kubectl -n security logs chat | grep -E "Shell in a container .*pod=shop"; }
check "the alert arrives in the chat" within_a_minute chat_has

step "Crash Kyverno"
kubectl cordon --selector kubernetes.io/os=linux # so that it cannot start again
kubectl -n security delete pod --selector app.kubernetes.io/component=admission-controller \
  --grace-period=0 --force
check "nothing starts in a namespace with policies" not starts other-team registry.k8s.io/pause:3.10
check "other namespaces do not notice" starts default registry.k8s.io/pause:3.10
kubectl delete validatingwebhookconfigurations,mutatingwebhookconfigurations \
  --selector webhook.kyverno.io/managed-by=kyverno
check "the way out in the guide works" starts other-team registry.k8s.io/pause:3.10
kubectl uncordon --selector kubernetes.io/os=linux
kubectl -n security rollout status deployment/kyverno-admission-controller --timeout=2m
check "Kyverno blocks again after its restart" \
  within_a_minute refused disallow-latest-tag-other-team starts other-team nginx

if (( failed > 0 || admission > 0 )); then
  step "Falco output"
  tail -30 "${falco_log}"
  exit 1
fi
