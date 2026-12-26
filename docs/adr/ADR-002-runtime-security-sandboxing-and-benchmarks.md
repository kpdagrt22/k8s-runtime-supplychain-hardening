# ADR-002: Runtime Security, gVisor Sandboxing, and Compliance Benchmarks

- **Status:** Accepted
- **Date:** 2026-12-21
- **Scope:** Mega-PR #2 (`feat/gvisor-falco-and-benchmarks`)
- **Related:** ADR-001 supply-chain and admission policies; Project 3 EKS 1.36 platform

## Context

Mega-PR #1 delivered the keyless supply-chain pipeline and Kyverno `v1.20.0`
native CEL admission policies (`ValidatingPolicy` + `ImageValidatingPolicy`)
with a `restricted` `mcp-sandboxed` namespace. Mega-PR #2 adds runtime depth for
CKS/Staff security:

- gVisor (`runsc`) sandboxing for untrusted MCP agent/tool workloads on EKS
  AL2023, including containerd 2.x/nodeadm node setup and a hardened sandboxed
  pod.
- Falco `0.45.2` modern-eBPF runtime detection with custom gateway/MCP rules
  validated in CI, operating inside Project 3's NAT-less VPC.
- kube-bench `v0.17.0` CIS Amazon EKS benchmark Job (`eks-1.8.0`) and Trivy
  Operator `0.39.0` (`trivy:0.77.0`, `eks-cis-1.4`) compliance reporting in a
  dedicated `security` namespace, with a report template.

Approved decisions from Step 1 carried forward: Kyverno `v1.20.0`/chart
`3.10.0`; dedicated `security` namespace and Project 4-owned deployment; NAT-less
ECR mirror overrides + `falcoctl` runtime artifact pulls disabled; gVisor
`release-20261221.0` on AL2023 containerd 2.x (`version = 3`); kube-bench
`v0.17.0` digest with `eks-1.8.0`; Trivy Operator `0.39.0` with `eks-cis-1.4`.

## Decisions

### 1. gVisor (`runsc`) on EKS AL2023 with containerd 2.x and nodeadm

- `sandboxing/runtimeclass-gvisor.yaml` defines `node.k8s.io/v1` `RuntimeClass`
  `gvisor` with `handler: runsc`.
- AL2023 uses `nodeadm`; containerd 2.x requires TOML `version = 3` and plugin ID
  `io.containerd.cri.v1.runtime`:
  `[plugins."io.containerd.cri.v1.runtime".containerd.runtimes.runsc]` with
  `runtime_type = "io.containerd.runsc.v1"`. `containerd-gvisor.toml` and
  `nodeadm-drop-in.yaml` provide the config; the drop-in installs at
  `/etc/eks/nodeadm.d/99-gvisor.yaml` so `nodeadm-run` merges it over user data
  and writes `/etc/containerd/config.toml`.
- `install-gvisor.sh` runs as root from EC2 user data on a new AL2023 node
  before `nodeadm-run` (or from a custom AMI build). It pins
  `release-20261221.0` and verifies SHA256 before extracting:
  - `gvisor-x86_64.tar.bz2` SHA256
    `e05d5b63a6625fe8305818deda245d67e86b4e6a449bb874c24856783c022fc1`
  - `gvisor-x86_64.tar.zstd` SHA256
    `185384be9823a7e01ed550149468e0ebdb280be48da710101b4559ff936088d4`
- Current gVisor releases are multi-file: `runsc`,
  `containerd-shim-runsc-v1`, and `gvisor-bin/` (sidecars executed by `runsc`).
  The installer copies all three under `/usr/local/bin`, keeping `gvisor-bin/`
  next to `runsc`; the old auto-download fallback is gone.
- The script intentionally does not run `nodeadm init` or restart
  containerd/kubelet in user data (EKS AL2023 documentation warns this breaks
  nodeadm-run ordering). For existing nodes, rebuild/replace nodes or bake a
  custom AMI in a dedicated sandbox NodePool.
- NAT-less VPC: GitHub downloads are unreachable by default; operators set
  `GVISOR_RELEASE_BASE_URL` to an internal S3/HTTPS mirror or bake the verified
  artifacts into an AMI.
- `sandboxing/mcp-agent-pod.yaml` runs in `mcp-sandboxed` with
  `runtimeClassName: gvisor`, `65532:65532`, read-only rootfs, drop ALL,
  RuntimeDefault seccomp, no service-account token, probes/resources, and the
  Karpenter toleration `dedicated=workloads:NoSchedule`. It uses the live
  keyless-signed demo digest from the trusted `main` supply-chain run as an
  admitted fixture (operators replace it with their signed untrusted MCP agent
  image digest).
- `sandboxing/networkpolicy.yaml` applies default-deny ingress/egress in
  `mcp-sandboxed` with explicit DNS, gateway (`apps`/gateway `:8080`), and
  kubelet-probe ingress allows. IMDS `169.254.169.254` is never allowlisted;
  Project 3 AL2023 nodes also enforce IMDSv2 `httpPutResponseHopLimit: 1`.
- `kyverno test sandboxing/tests` proves the pod passes the three
  `ValidatingPolicy` controls (latest-tag, privileged, hostPath) — 3 passed.

**EKS 1.36 Nitro Sandbox alternative:** AWS EKS `1.36` now offers native
hardware-isolated Nitro Sandbox runtime classes (`isolated-sandbox` and
`confidential-sandbox`) on supported EC2 instance types, with per-pod Cedar
policy enforcement, optional encrypted images, and attestation. This
repository implements the requested gVisor `runsc` path because it is portable
to existing AL2023 x86 nodes and containerd handlers; Nitro Sandbox is noted
as a complementary/stronger isolation option for production workloads that can
use supported instance types.

### 2. Falco modern-eBPF values and custom MCP runtime rules

> **Changed on 2026-12-26:** the rules watch any workload in the namespaces you
> name, not only the gateway, and are in `falco-rules/rules.yaml`. The Falco chart
> creates the ConfigMap `falco-rules`.

- Chart `falcosecurity/falco` `9.2.2` (`appVersion 0.45.2`, repo
  `https://falcosecurity.github.io/charts`), container
  `falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e`.
- `falco-rules/values.yaml` sets:
  - `driver.kind: modern_ebpf` (no kernel module build; AL2023 kernel 6.1 has
    BTF support).
  - `driver.modernEbpf.leastPrivileged: true` — uses capabilities `CAP_BPF`,
    `CAP_SYS_RESOURCE`, `CAP_PERFMON`, `CAP_SYS_PTRACE` instead of a fully
    privileged container.
  - `driver.loader.enabled: false` — no driver-loader init container.
  - `falcoctl.artifact.install.enabled: false` and
    `falcoctl.artifact.follow.enabled: false` — the chart's default
    `falco-rules:5` pulls reach `falcosecurity.github.io`/GHCR, which are
    unreachable from Project 3's NAT-less VPC; no runtime network dependency.
  - `falco.rules_files: [/etc/falco/rules.d/mcp-runtime-rules.yaml]` with a
    ConfigMap volume mounted read-only under `/etc/falco/rules.d/` from
    repo-managed `falco-rules/mcp-runtime-rules.yaml`.
  - ECR mirror override guidance for `image.registry`/`repository`/`tag`
    (`docker.io/falcosecurity/falco:0.45.2` cannot be pulled without NAT unless
    mirrored).
- Custom self-contained rules (`falco-rules/mcp-runtime-rules.yaml`) target the
  gateway container (`container.name = gateway` from Project 3's chart):
  1. `Unexpected Shell Spawned in Gateway Container` — execve/execveat of shell
     binaries in the distroless gateway container.
  2. `Sensitive Secret File Read by Gateway Container` — open-for-read of
     `/var/run/secrets/...`, `/run/secrets/...`, `/etc/shadow`, or `/proc/1/environ`.
  3. `Outbound Connection to IMDS` — outbound TCP/UDP connection to
     `169.254.169.254`, also when it fails. Until 25 Dec 2026 the rule missed
     connections that failed at once, because Falco then has no `fd.sip`.
- **CI validation:** pinned Falco container runs `falco --validate
  /rules/mcp-runtime-rules.yaml` (must pass) and `falco --validate
  /rules/tests/invalid-rule.yaml` (unknown field `mcp_nonexistent_field`, must
  fail). `falco --validate` accepts a rules YAML list (rule/macro/list), not a
  Falco config map; config validation uses `falco -c falco.yaml --dry-run`.
- **gVisor visibility tradeoff:** Falco's modern-eBPF probe observes host
  syscalls; gVisor `runsc` executes container syscalls inside its user-space
  Sentry, so host-side Falco syscall rules do not reliably see syscall events
  originating *inside* gVisor sandboxes. Detection for gVisor pods therefore
  relies primarily on Kyverno admission, NetworkPolicy/IMDSv2 isolation, and
  gVisor's own boundary; Falco custom gateway rules retain full value on
  `runc` workloads (the Project 3 gateway) and on host/`runsc` process-level
  activity. This is accepted rather than running an in-sandbox agent.

### 3. Dedicated `security` namespace and PSA boundary

- `benchmarks/security-namespace.yaml` creates `security` with
  `pod-security.kubernetes.io/enforce/audit/warn: privileged` and an annotation
  documenting why: Falco modern-eBPF needs hostPath `/sys/kernel`, `/host/proc`,
  container-engine sockets and elevated capabilities even in least-privileged
  mode; the kube-bench EKS Job needs `hostPID: true` and read-only hostPath
  mounts (`/var/lib/kubelet`, `/etc/systemd`, `/etc/kubernetes`); Trivy
  Operator's optional node-collector uses hostPath (disabled in the lab via
  `operator.infraAssessmentScannerEnabled: false`).
- Project 3's `apps` (already `restricted`) and `platform`/`observability`
  (baseline) are untouched; `mcp-sandboxed` stays `restricted`. Kyverno
  policies match only `apps`/`mcp-sandboxed`; chart webhook excludes
  `kube-system` and `security`.
- **Checkov:** The kube-bench Job carries inline `checkov.io/skip1..skip11`
  annotations documenting each node-scanner exception (hostPID, hostPath,
  root/capabilities, short-lived Job outside application workload policy).
  Test fixtures under `policies/tests` are excluded from Checkov via
  `skip_path` because they are intentionally insecure Kyverno test inputs. All
  other raw manifests (sandbox pod/NetworkPolicy/RuntimeClass, security
  namespace, hardened demo Deployment/Service/NetworkPolicy) pass Checkov with
  0 failures.

### 4. Benchmarks: kube-bench EKS and Trivy Operator

- **kube-bench:** `benchmarks/kube-bench-eks-job.yaml` pins
  `aquasec/kube-bench:v0.17.0@sha256:6ec44f70a156bc2b622a421c6848b280bfd514fd28ae198d8e78ea1c943984ea`
  (upstream `job-eks.yaml` still uses `:latest` and `--benchmark eks-1.5.0`);
  Project 4 runs `--benchmark eks-1.8.0` (latest config shipped at `v0.17.0`)
  with targets `node,policies,managedservices,controlplane`, hostPID, and
  read-only hostPath mounts in `security`. Jobs run with
  `automountServiceAccountToken: false`, `backoffLimit: 0`, and TTL 86400.
  EKS-managed control-plane findings are reported as inherited/NotScored.
- **Trivy Operator:** `benchmarks/trivy-operator-values.yaml` targets chart
  `0.39.0` (`appVersion 0.37.0`) in `security` with Trivy `0.77.0` (mirror
  default `mirror.gcr.io/aquasec/trivy:0.77.0`, ECR override guidance
  documented), `severity: CRITICAL,HIGH`, `ignoreUnfixed: false`, storage class
  disabled, concurrency capped at 5, vulnerability/config-audit/RBAC/
  exposed-secret/SBOM and cluster-compliance scanners enabled,
  `infraAssessmentScannerEnabled: false` (avoids hostPath node-collector in
  lab), and `compliance.specs` = `eks-cis-1.4`, `k8s-pss-baseline-0.1`,
  `k8s-pss-restricted-0.1`. The chart ships `templates/specs/eks-cis-1.4.yaml`
  and renders the EKS CIS ClusterComplianceReport.
- **NAT-less VPC:** mirror Trivy, trivy-db, trivy-java-db (and node-collector
  if enabled), kube-bench, Falco, and gVisor artifacts into ECR/S3; the default
  `mirror.gcr.io` and Docker Hub registries are not reachable without NAT.
- `benchmarks/compliance-report-template.md` structures evidence for CIS EKS
  `eks-1.8.0`, Trivy `ClusterComplianceReport`/`VulnerabilityReport`/config/RBAC/
  exposed-secret/SBOM reports, Kyverno policy reports, Falco findings, gVisor
  status, inherited AWS controls, remediation owners, and sign-off, with
  explicit redaction rules.

### 5. CI validation extension

`scripts/validate-k8s.sh` now pulls/lints/templates three charts with Helm
`3.22.2` and repository values:

- Kyverno `3.10.0` (`policies/kyverno-values.yaml`)
- Falco `9.2.2` (`falco-rules/values.yaml`)
- Trivy Operator `0.39.0` (`benchmarks/trivy-operator-values.yaml`)

Rendered charts and raw policy/sandbox/benchmark/fixture manifests are validated
with kubeconform `v0.8.0` `-strict` at Kubernetes `1.36.0` using pinned Datree
CRD catalog commit `6e41066928e40c53fca051e347546547ec96bb43` (CRD envelopes
skipped via `-skip CustomResourceDefinition`). `.github/workflows/ci.yml`
additionally runs:

- `kyverno test policies/tests` and `kyverno test sandboxing/tests`
- pinned Falco container `--validate` positive and negative fixtures
- Trivy `v0.77.0` `config --exit-code 1 --severity CRITICAL .`
- Checkov Kubernetes (`skip_path` excludes `policies/tests` only; kube-bench
  exceptions are inline skips)
- yamllint, `bash -n` (including `install-gvisor.sh`), actionlint, Gitleaks.

## Consequences

**Positive:** untrusted MCP workloads gain kernel-isolated gVisor execution on
AL2023 with pinned multi-file artifacts and nodeadm-native config; Falco
custom rules validate deterministically in CI and detect gateway shell/secret/
IMDS abuse without runtime artifact pulls; CIS EKS and Trivy Operator reports
provide auditable compliance evidence in an isolated `security` namespace.

**Tradeoffs / follow-ups:**

- Falco host-side syscall visibility into gVisor sandboxes is limited by Sentry
  user-space architecture; pair gVisor with Kyverno/NetworkPolicy/IMDSv2 (done)
  and document detection gaps. Evaluate EKS 1.36 Nitro Sandbox in production.
- `security` namespace enforces `privileged` PSA by design; access to create
  workloads there must be restricted via RBAC/Argo CD project boundaries.
- Falco least-privileged modern eBPF still requires hostPath mounts and four
  Linux capabilities; `security` namespace PSA and dedicated node placement
  mitigate but do not remove host-level privilege.
- kube-bench Job requires 11 documented Checkov inline skips; node-level
  scanners are excluded from application hardening policy by design and
  isolated in `security`.
- Trivy Operator node-collector/infra assessment is disabled in the lab; enable
  only with a deliberate hostPath/PSA exception and ECR-mirrored node-collector.
- NAT-less operation requires mirroring all public images/artifacts to
  ECR/S3; default chart registries are documented but not reachable in Project
  3's private subnets.
- Positive signed-image admission for `mcp-sandboxed` relies on registry/Rekor
  reachability; the demo pod fixture uses the live signed digest from the
  trusted `main` supply-chain run, and operator deployments should align
  `ImageValidatingPolicy` and pod references with the ECR mirror if used.
