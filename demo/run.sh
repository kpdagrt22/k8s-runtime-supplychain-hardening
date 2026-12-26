#!/usr/bin/env bash
# The story of the demo. Started by demo/compose.yaml in a throwaway cluster. The
# exit code is 0 only if everything happened as announced.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
OUR_IMAGE=ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app
UNSIGNED="${OUR_IMAGE}:d817731bfefc8e0e1969ba5a9cd53bc7451accb8@sha256:837d4e68198b0d6cabc58c00841178a9db8a2084a8e32148133fbd2131ff2e1e"
SIGNED="${OUR_IMAGE}:88a2ec75da0daf3c2e88a8b32239a7bcff86d179"

log="$(mktemp)"
trap 'status=$?; if (( status != 0 )); then echo; echo "The demo failed. The last output:"; tail -20 "${log}"; fi' EXIT
quietly() { "$@" >>"${log}" 2>&1; }

step() { echo; echo "$*"; }
wrong=0
result() { # what, as announced (true or false), what happened
  printf '  %-46s %s\n' "$1" "$3"
  if [[ "$2" != true ]]; then
    echo "  ^ this is not what should happen"
    wrong=$((wrong + 1))
  fi
}

policies() { # helm arguments...
  helm upgrade --install workload-policies charts/workload-policies --namespace kyverno \
    --values policies/workload-policies-values.yaml --set 'namespaces={shop}' "$@"
}
start() { # arguments of kubectl run...
  kubectl --namespace shop run "try-${RANDOM}" --restart=Never "$@" 2>&1
}
refused() { # what, command...
  local output
  if output="$("${@:2}")"; then
    result "$1" false "STARTED"
  elif [[ "${output}" =~ Policy\ ([a-z0-9-]+)\ failed ]]; then
    result "$1" true "REFUSED by ${BASH_REMATCH[1]}"
  else
    echo "${output}" >>"${log}"
    result "$1" false "FAILED for another reason: ${output:0:200}"
  fi
}
running() {
  kubectl --namespace shop get pods --field-selector=status.phase=Running --output json |
    jq -r '[.items[] | select(.metadata.deletionTimestamp == null) | .metadata.labels.app] | unique | join(", ")'
}

if [[ -n "$(kubectl get namespace shop --ignore-not-found 2>>"${log}")" ]]; then
  echo "The demo needs a new cluster. First run: docker compose -f demo/compose.yaml down --volumes" >>"${log}"
  exit 1
fi

step "A team already runs five workloads"
quietly kubectl apply -f demo/shop.yaml
for workload in $(kubectl --namespace shop get deployments,daemonsets --output name); do
  quietly kubectl --namespace shop rollout status "${workload}" --timeout=5m
done
before="$(running)"
echo "  ${before}"

step "Install Kyverno and the policies (one or two minutes). They only report."
quietly helm repo add kyverno https://kyverno.github.io/kyverno
quietly helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 \
  --namespace kyverno --create-namespace --wait --timeout 8m
quietly policies --set mode=report

step "Which workloads would not start again if the policies blocked?"
for _ in $(seq 1 40); do
  status=0
  list="$(bash scripts/what-would-break.sh --namespace shop --owner-label team 2>&1)" || status=$?
  if (( status != 2 )); then # 2: not everything was checked yet
    break
  fi
  sleep 5
done
echo
sed 's/^/  /' <<<"${list}"
if (( status != 1 )); then
  exit 1
fi

step "Now the policies block"
quietly policies --set mode=block
for _ in $(seq 1 30); do
  if ! start --image=registry.k8s.io/pause --dry-run=server >>"${log}"; then
    break
  fi
  sleep 2
done
after="$(running)"
result "Everything that runs keeps running" "$([[ "${after}" == "${before}" ]] && echo true)" "${after}"

step "Try to start something bad"
refused "An image without a fixed version" start --image=registry.k8s.io/pause
refused "An image from Docker Hub" start --image=nginx:1.27
refused "Our image, but nobody signed it" start --image="${UNSIGNED}"
refused "The same image, hidden in a volume" start --image=registry.k8s.io/pause:3.10 --overrides \
  '{"spec": {"volumes": [{"name": "tools", "image": {"reference": "'"${UNSIGNED}"'"}}]}}'
refused "A container that can take over the node" start --image=registry.k8s.io/pause:3.10 --privileged
website="$(kubectl --namespace shop get pods --selector app=website --output name)"
debug() { kubectl --namespace shop debug "${website}" --image=busybox:1.37 --profile=general 2>&1; }
refused "A debug container in a running pod" debug
if output="$(start --image="${SIGNED}")"; then
  result "Our image, signed by our build" true "STARTED"
else
  result "Our image, signed by our build" false "${output:0:200}"
fi

step "The night after: all pods restart"
quietly kubectl --namespace shop delete pod --all --timeout=2m
quietly kubectl --namespace shop rollout status deployment/website --timeout=2m
sleep 15 # time for the others to come back, which they must not
after="$(running)"
result "Came back" "$([[ "${after}" == website ]] && echo true)" "${after}"
echo "  The other four were on the list."

if (( wrong > 0 )); then
  exit 1
fi
cat <<'END'

The cluster still runs, so you can try something yourself:
  docker compose -f demo/compose.yaml run --rm demo bash
Remove it:
  docker compose -f demo/compose.yaml down --volumes
END
