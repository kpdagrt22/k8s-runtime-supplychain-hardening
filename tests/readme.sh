#!/usr/bin/env bash
# Runs the commands of the README, in order, so that none of them is wrong. Those
# for "your cluster" run in a new cluster of the demo. Needs Docker with Compose.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
trap 'docker compose -f demo/compose.yaml down --volumes >/dev/null 2>&1' EXIT

run() {
  echo "==> $1"
  case "$1" in
    "git clone"*) ;; # this is a clone already
    *what-would-break*)
      # Again until Kyverno has checked everything. Nothing runs that breaks a rule.
      docker compose -f demo/compose.yaml run --rm -T demo bash -c "
        cd /tmp # it downloads the script, and the repository is read-only here
        for _ in \$(seq 1 30); do $1 && exit; sleep 5; done; exit 1"
      ;;
    helm* | kubectl*)
      docker compose -f demo/compose.yaml run --rm -T demo bash -ec "$1"
      ;;
    *) bash -ec "$1" ;;
  esac
}

blocks=0
block=""
while IFS= read -r line; do
  case "${line}" in
    '```bash') block=" " ;;
    '```')
      if [[ -n "${block}" ]]; then
        commands="${block# }"
        commands="${commands%$'\n'}"
        if [[ "${commands}" == "git clone"* ]]; then
          commands="${commands#*$'\n'cd *$'\n'}" # what comes after git clone and cd
        fi
        run "${commands}" </dev/null
        blocks=$((blocks + 1))
        block=""
      fi
      ;;
    *) if [[ -n "${block}" ]]; then block+="${line}"$'\n'; fi ;;
  esac
done < README.md

if (( blocks < 4 )); then
  echo "error: found only ${blocks} blocks of commands in the README" >&2
  exit 1
fi
echo "All ${blocks} blocks of commands in the README work."
