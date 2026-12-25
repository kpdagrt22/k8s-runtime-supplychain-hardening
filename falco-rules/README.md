# Falco Runtime Rules (`falco-rules/`)

Custom Falco `0.45.2` rules for the Project 3 MCP OAuth 2.1 gateway and
modern-eBPF Helm values for `falcosecurity/falco` chart `9.2.2`.

## Files

| File | Purpose |
| --- | --- |
| `mcp-runtime-rules.yaml` | Self-contained custom rules: unexpected shell spawn in gateway container, sensitive secret file read by gateway container, outbound connection to IMDS `169.254.169.254`, also when it is blocked or refused |
| `tests/invalid-rule.yaml` | Intentionally invalid rule (`mcp_nonexistent_field`) used as the negative `falco --validate` fixture |
| `tests/detect.sh` | Starts Falco with these rules on the kernel of the machine, does what they must catch in a test container, and checks the alerts. Runs in CI |
| `values.yaml` | Falco chart `9.2.2` values: `driver.kind: modern_ebpf`, `leastPrivileged: true`, `driver.loader.enabled: false`, `falcoctl` pulls disabled, repo-managed rules ConfigMap mounted at `/etc/falco/rules.d/`, ECR mirror guidance |

## Validation (CI and local)

Pinned Falco container:
`falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e`

```bash
# Positive: custom rules must validate (exit 0)
docker run --rm -v "$PWD/falco-rules:/rules:ro" \
  falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e \
  /usr/bin/falco --validate /rules/mcp-runtime-rules.yaml

# Negative: broken fixture must fail validation (non-zero exit)
if docker run --rm -v "$PWD/falco-rules:/rules:ro" \
  falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e \
  /usr/bin/falco --validate /rules/tests/invalid-rule.yaml; then
  echo "error: invalid-rule.yaml unexpectedly validated" >&2
  exit 1
fi
```

`falco --validate` expects a rules file (YAML list of `rule`/`macro`/`list`
items), not a Falco configuration map; configuration validation uses
`falco -c falco.yaml --dry-run`. The rules file is self-contained so it
validates without upstream rule macros.

Do the rules also fire? This starts Falco on your own kernel (Linux, or Docker
Desktop) and takes about 15 seconds:

```bash
bash falco-rules/tests/detect.sh
```

## Helm chart values and NAT-less notes

- `driver.kind: modern_ebpf` selects the modern eBPF probe (no kernel module
  build/loader); `driver.modernEbpf.leastPrivileged: true` uses capabilities
  `CAP_BPF`, `CAP_SYS_RESOURCE`, `CAP_PERFMON`, `CAP_SYS_PTRACE` instead of a
  fully privileged container. The DaemonSet still mounts host paths
  (`/sys/kernel`, `/host/proc`, container-engine sockets), so it must run in
  the dedicated `security` namespace with the documented privileged PSA
  boundary (see ADR-002), never in `apps` or `mcp-sandboxed`.
- `falcoctl.artifact.install.enabled` and `falcoctl.artifact.follow.enabled`
  are disabled because Project 3's VPC has no NAT Gateway and cannot reach
  GHCR/falcosecurity indexes at runtime. `falco.rules_files` loads only the
  repo-managed `mcp-runtime-rules.yaml` mounted from ConfigMap
  `falco-mcp-runtime-rules` at `/etc/falco/rules.d/`.
- Mirror `docker.io/falcosecurity/falco:0.45.2` to ECR and override
  `image.registry`/`repository`/`tag` (example in `values.yaml`) for NAT-less
  clusters. If enabling falcoctl in a connected cluster, mirror
  `falcosecurity/falcoctl:0.14.3` and the rules artifact as well.

### Install (CI does the same on a throwaway cluster)

```bash
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm repo update falcosecurity

kubectl create namespace security --dry-run=client -o yaml | kubectl apply -f -
kubectl -n security create configmap falco-mcp-runtime-rules \
  --from-file=mcp-runtime-rules.yaml=falco-rules/mcp-runtime-rules.yaml \
  --dry-run=client -o yaml | kubectl apply -f -

helm upgrade --install falco falcosecurity/falco \
  --version 9.2.2 \
  --namespace security \
  --values falco-rules/values.yaml
```

## Detection scope and gVisor visibility tradeoff

- Rules target the gateway container by `container.name = gateway` (matching
  the Project 3 gateway chart container name) and detect shell exec, sensitive
  secret file opens, and IMDS connections.
- Falco's host modern-eBPF probe observes host syscalls for `runc`/regular
  containers. Syscalls inside gVisor `runsc` sandboxes are handled by the
  gVisor Sentry in user space and are largely opaque to host-side Falco
  syscall probes; gVisor pods therefore rely primarily on admission policy,
  NetworkPolicy, IMDSv2 hop-limit protections, and gVisor isolation itself.
  See ADR-002.
