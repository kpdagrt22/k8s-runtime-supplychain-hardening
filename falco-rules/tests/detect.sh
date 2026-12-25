#!/usr/bin/env bash
# Starts Falco with the repository rules on the kernel of this machine, does
# what the rules must catch in a throwaway container, and checks the alerts.
# Needs Docker and a kernel with eBPF. Nothing leaves the test container: it has
# no network, and it plays the metadata service itself.
set -euo pipefail

# Git Bash on Windows: keep container paths as they are, use a Windows host path.
export MSYS_NO_PATHCONV=1
RULES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
FALCO_IMAGE="${FALCO_IMAGE:-falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e}"
APP_IMAGE="python:3.12-alpine@sha256:3ed2b2d6f92e4b4fce1ae0ea0e6759f05799626387ec288962e947565ab7d3dc"
FALCO="falco-rule-test"
APP="gateway" # the rules match this container name

for name in "${FALCO}" "${APP}"; do
  if docker container inspect "${name}" >/dev/null 2>&1; then
    echo "error: a container named ${name} already exists" >&2
    exit 1
  fi
done
trap 'docker rm -f "${FALCO}" "${APP}" >/dev/null 2>&1 || true' EXIT

docker run -d --name "${FALCO}" --privileged \
  -v /var/run/docker.sock:/host/var/run/docker.sock:ro \
  -v /proc:/host/proc:ro \
  -v /etc:/host/etc:ro \
  -v "${RULES_DIR}:/rules:ro" \
  "${FALCO_IMAGE}" falco -r /rules/mcp-runtime-rules.yaml \
  -o engine.kind=modern_ebpf >/dev/null

for _ in $(seq 1 30); do
  if docker logs "${FALCO}" 2>&1 | grep -q "Opening 'syscall' source"; then
    break
  fi
  sleep 1
done
sleep 3

docker run -d --name "${APP}" --network none --cap-add NET_ADMIN \
  "${APP_IMAGE}" sleep 120 >/dev/null
sleep 3 # Falco looks up the container name in the background

docker exec "${APP}" sh -c 'cat /etc/shadow >/dev/null'
docker exec -i "${APP}" python3 - <<'PY'
import socket, subprocess

def connect(address):
    with socket.socket() as s:
        try:
            s.connect(address)
            print(address, "connected")
        except OSError as e:
            print(address, e.strerror)

connect(("127.0.0.1", 9))             # must not raise an alert
connect(("169.254.169.254", 80))      # no route: fails at once
subprocess.run("ip link set lo up; ip addr add 169.254.169.254/32 dev lo", shell=True, check=True)
connect(("169.254.169.254", 80))      # refused
server = socket.create_server(("169.254.169.254", 80))
connect(("169.254.169.254", 80))      # succeeds
PY

# name|pattern in the alert
CHECKS=(
  "shell in the gateway container|Unexpected shell spawned in gateway container .*command=sh -c"
  "read of /etc/shadow|Sensitive secret file read by gateway container .*file=/etc/shadow"
  "metadata service, no route|AWS IMDS .*addr=169.254.169.254:80 result=ENETUNREACH"
  "metadata service, refused|AWS IMDS .*addr=169.254.169.254:80 result=ECONNREFUSED"
  "metadata service, connected|AWS IMDS .*addr=169.254.169.254:80 result=SUCCESS"
)
failed=0
for _ in $(seq 1 10); do
  sleep 1
  alerts="$(docker logs "${FALCO}" 2>/dev/null)"
  failed=0
  for check in "${CHECKS[@]}"; do
    grep -Eq "${check#*|}" <<< "${alerts}" || failed=$((failed + 1))
  done
  if (( failed == 0 )); then
    break
  fi
done

echo
for check in "${CHECKS[@]}"; do
  if grep -Eq "${check#*|}" <<< "${alerts}"; then
    echo "PASS  ${check%%|*}"
  else
    echo "FAIL  ${check%%|*}"
  fi
done
if grep "AWS IMDS" <<< "${alerts}" | grep -qv "169.254.169.254"; then
  echo "FAIL  alert for an address that is not the metadata service"
  failed=$((failed + 1))
else
  echo "PASS  no alert for another address"
fi

if (( failed > 0 )); then
  echo
  echo "Falco output:"
  docker logs "${FALCO}" 2>&1 | tail -40
  exit 1
fi
