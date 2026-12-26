#!/usr/bin/env bash
# Starts Falco with the repository rules on the kernel of this machine, does
# what the rules must catch in throwaway containers, and checks the alerts.
# Needs Docker and a kernel with eBPF. Nothing leaves the test containers: they
# have no network, and play the metadata service themselves.
set -euo pipefail

# Git Bash on Windows: keep container paths as they are, use a Windows host path.
export MSYS_NO_PATHCONV=1
RULES_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && { pwd -W 2>/dev/null || pwd; })"
FALCO_IMAGE="${FALCO_IMAGE:-falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e}"
APP_IMAGE="python:3.12-alpine@sha256:3ed2b2d6f92e4b4fce1ae0ea0e6759f05799626387ec288962e947565ab7d3dc"
FALCO="falco-test"
WATCHED="falco-test-shop"
QUIET="falco-test-quiet" # watched, but all of this is normal for it
OTHER="falco-test-other" # not watched
DEBUG="falco-test-debug" # starts with a shell and a terminal, as `kubectl debug -it` does

for name in "${FALCO}" "${WATCHED}" "${QUIET}" "${OTHER}" "${DEBUG}"; do
  if docker container inspect "${name}" >/dev/null 2>&1; then
    echo "error: a container named ${name} already exists" >&2
    exit 1
  fi
done
trap 'docker rm -f "${FALCO}" "${WATCHED}" "${QUIET}" "${OTHER}" "${DEBUG}" >/dev/null 2>&1 || true' EXIT

docker run -d --name "${FALCO}" --privileged \
  -v /var/run/docker.sock:/host/var/run/docker.sock:ro \
  -v /proc:/host/proc:ro \
  -v /etc:/host/etc:ro \
  -v "${RULES_DIR}:/rules:ro" \
  "${FALCO_IMAGE}" falco -r /rules/rules.yaml -r /rules/tests/settings.yaml \
  -o engine.kind=modern_ebpf >/dev/null

for _ in $(seq 1 30); do
  if docker logs "${FALCO}" 2>&1 | grep -q "Opening 'syscall' source"; then
    break
  fi
  sleep 1
done
sleep 3

# The first process is a shell, as in many images. That is no alert.
for name in "${WATCHED}" "${QUIET}" "${OTHER}"; do
  docker run -d --name "${name}" --network none --cap-add NET_ADMIN \
    "${APP_IMAGE}" sh -c 'sleep 120; echo done' >/dev/null
done
docker run -d --tty --name "${DEBUG}" --network none "${APP_IMAGE}" sh >/dev/null
sleep 3 # Falco looks up the container names in the background

for name in "${QUIET}" "${OTHER}" "${WATCHED}"; do
  docker exec "${name}" sh -c 'cat /etc/shadow /proc/1/environ >/dev/null'
  docker exec -i "${name}" python3 - <<'PY'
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
done

# name|pattern in the alert
CHECKS=(
  "a shell|Shell in a container .*container=${WATCHED} .*command=sh -c cat"
  "a shell with a terminal as the first process|Shell in a container .*container=${DEBUG} .*command=sh "
  "a read of /etc/shadow|Read of a secret .*container=${WATCHED} .*file=/etc/shadow"
  "a read of the environment of a process|Read of a secret .*container=${WATCHED} .*file=/proc/1/environ"
  "the metadata service, no route|metadata service .*container=${WATCHED} .*addr=169.254.169.254:80 result=ENETUNREACH"
  "the metadata service, refused|metadata service .*container=${WATCHED} .*addr=169.254.169.254:80 result=ECONNREFUSED"
  "the metadata service, connected|metadata service .*container=${WATCHED} .*addr=169.254.169.254:80 result=SUCCESS"
  "the metadata service from a container that is not watched|metadata service .*container=${OTHER} "
)
# Must not be in any alert.
QUIET_CHECKS=(
  "a shell script that starts a container|command=sh -c sleep"
  "another address|metadata service .*addr=127"
  "a container that is an exception|container=${QUIET} "
  "a shell in a container that is not watched|Shell in a container .*container=${OTHER} "
  "a secret in a container that is not watched|Read of a secret .*container=${OTHER} "
)
for _ in $(seq 1 10); do
  sleep 1
  alerts="$(docker logs "${FALCO}" 2>/dev/null)"
  missing=0
  for check in "${CHECKS[@]}"; do
    grep -Eq "${check#*|}" <<< "${alerts}" || missing=1
  done
  if (( missing == 0 )); then
    break
  fi
done

echo
failed=0
for check in "${CHECKS[@]}"; do
  if grep -Eq "${check#*|}" <<< "${alerts}"; then
    echo "PASS  alert for ${check%%|*}"
  else
    echo "FAIL  alert for ${check%%|*}"
    failed=1
  fi
done
for check in "${QUIET_CHECKS[@]}"; do
  if grep -Eq "${check#*|}" <<< "${alerts}"; then
    echo "FAIL  no alert for ${check%%|*}"
    failed=1
  else
    echo "PASS  no alert for ${check%%|*}"
  fi
done

if (( failed > 0 )); then
  echo
  echo "Falco output:"
  docker logs "${FALCO}" 2>&1 | tail -40
  exit 1
fi
