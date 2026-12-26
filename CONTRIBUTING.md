# Contributing

Bug reports, questions and pull requests are welcome. For anything larger than a small fix, open an issue first, so that we agree on the approach before you write code.

Report security problems privately, as described in [SECURITY.md](SECURITY.md), never in a public issue.

## Test your change

You need Bash, Docker, [Helm](https://helm.sh) 3.22 and the [Kyverno command line tool](https://github.com/kyverno/kyverno/releases/tag/v1.20.0) 1.20.0.

```bash
bash scripts/test-policies.sh        # the policies and the chart, in a few seconds
bash scripts/validate-k8s.sh         # all manifests against the Kubernetes schemas
bash scripts/red-team-verify.sh --offline
bash falco-rules/tests/detect.sh     # Linux or Docker Desktop
docker compose -f demo/compose.yaml run --rm demo
```

The full test needs a throwaway Linux machine (amd64, systemd) with `helm`, `kubectl` and `jq`. It installs programs and needs root, so do not run it on your own computer:

```bash
sudo bash tests/cluster/start-k3s.sh
KUBECONFIG=/etc/rancher/k3s/k3s.yaml bash tests/cluster/run.sh
```

CI runs all of this for each pull request, and takes about ten minutes.

## Before you open a pull request

- Keep it to one change, and add a test that fails without it. For a rule, add a pod that is refused and one that is accepted to [`policies/tests`](policies/tests).
- If you change how the policies behave in a running cluster, extend [`tests/cluster/run.sh`](tests/cluster/run.sh).
- Every command in the README runs in CI. If you change one, run `bash tests/readme.sh`.
- Never commit account numbers, keys or kubeconfig files.
