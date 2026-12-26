# ADR-003: Offline-First Red-Team Verification and Portfolio Synthesis

- **Status:** Accepted
- **Date:** 2026-12-22
- **Scope:** Mega-PR #3 (`feat/red-team-and-portfolio-synthesis`)
- **Related:** ADR-001 supply-chain and admission policies; ADR-002 runtime security, sandboxing, and benchmarks; Projects 1-3

## Context

Project 4 now has three completed implementation Mega-PRs before this one:

- **PR #1:** supply-chain workflow (Syft SPDX SBOM, Trivy CRITICAL image/config
  gates, Cosign keyless GitHub OIDC signing + Rekor verification), Kyverno
  `v1.20.0`/chart `3.10.0` native CEL policies (`ValidatingPolicy` +
  `ImageValidatingPolicy` after Kyverno 1.20 removed legacy
  `ClusterPolicy` execution), `kyverno test` unit tests, restricted
  `mcp-sandboxed` namespace baseline.
- **PR #2:** gVisor `release-20261221.0` sandboxing on EKS AL2023 containerd
  2.x/nodeadm, hardened sandboxed MCP agent pod + default-deny/IMDS-blocking
  NetworkPolicy, Falco `9.2.2`/`0.45.2` modern-eBPF values and custom MCP
  runtime rules with `falco --validate` CI checks, dedicated `security`
  namespace, kube-bench `v0.17.0` EKS Job (`eks-1.8.0`), Trivy Operator
  `0.39.0` (`trivy:0.77.0`, `eks-cis-1.4`), and compliance report template.

The final Mega-PR must (1) provide a reproducible red-team verification harness
that re-proves those controls on every future push without mutating a cluster
in CI, and (2) synthesize the four-repository portfolio (Projects 1-4) for
`thisiskp.in` and the GitHub profile using only verified facts.

## Decisions

### 1. Offline-first red-team harness as the CI default

`scripts/red-team-verify.sh` defaults to `--offline` (no Kubernetes API
access). `.github/workflows/ci.yml` runs **both** `bash -n
scripts/red-team-verify.sh` and `bash scripts/red-team-verify.sh --offline` on
every PR/push, alongside the existing Kyverno/Falco/Helm/kubeconform/Trivy/
Checkov checks.

Offline checks performed by the harness:

1. **Tool pin verification:** resolves Kyverno CLI (`KYVERNO_BIN`,
   `.ci/bin/kyverno`, or `PATH`) and requires `v1.20.0`.
2. **Kyverno `apply` red-team matrix** against `policies/tests/red-team/`
   (intentionally outside the repo root Checkov scope via the existing
   `policies/tests` skip path):
   - `unsigned-image-pod.yaml` (a real in-scope GHCR image without a
     signature) → rejected by `verify-signatures-demo-app`
     (`ImageValidatingPolicy`) with "no signatures found".
   - `signed-image-pod.yaml` (a real in-scope GHCR image, signed by the
     supply-chain workflow) → accepted by all four policies.
   - `privileged-pod.yaml` (`securityContext.privileged: true`) → rejected by
     `disallow-privileged`.
   - `latest-tag-pod.yaml` and `latest-tag-deployment.yaml` (`:latest`) →
     rejected by `disallow-latest-tag`.
   - `hostpath-pod.yaml` (`hostPath` volume) → rejected by `disallow-hostpath`.
   - `compliant-pod.yaml` (pinned image, restricted security context) →
     accepted by all four policies.
3. **Kyverno unit tests:** `kyverno test policies/tests` and
   `kyverno test sandboxing/tests`.
4. **Falco rule validation:** pinned container
   `falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e`
   runs `/usr/bin/falco --validate` on:
   - `falco-rules/mcp-runtime-rules.yaml` → must report `Ok` (exit 0).
   - `falco-rules/tests/invalid-rule.yaml` → must report `Invalid` (non-zero);
     the harness treats the rejection as PASS.
5. **Structured summary:** a uniform `CHECK | RESULT | DETAIL` table plus
   `Summary: N passed, M failed`; any FAIL exits non-zero so regressions fail
   CI. The offline harness needs no cluster and no kubeconfig.

### 2. Live mode is operator-driven, read-only/server-dry-run only

`scripts/red-team-verify.sh --live` is for an operator workstation with
`kubectl` access to the Project 3 cluster. Since 25 Dec 2026, CI also runs it on
its own throwaway cluster (`tests/cluster/`), because offline checks cannot show
that the components work together. It:

- Requires `kubectl` and a reachable API server; exits with a clear error
  otherwise.
- Performs read-only checks:
  - Kyverno `ValidatingPolicy` objects `disallow-latest-tag`,
    `disallow-privileged`, `disallow-hostpath` and `ImageValidatingPolicy`
    `verify-signatures-demo-app` exist.
  - `security/falco` DaemonSet and `security/falco-mcp-runtime-rules`
    ConfigMap exist.
  - `security` `ClusterComplianceReport/eks-cis-1.4` exists (Trivy Operator).
  - `RuntimeClass/gvisor` handler is `runsc`.
- Runs `kubectl apply --dry-run=server` on the seven red-team fixtures: five
  negative manifests must be denied, and `compliant-pod.yaml` and
  `signed-image-pod.yaml` must be accepted. Each denial must give the expected
  reason, so a webhook that is down or too slow does not count. In a
  `restricted` namespace, Pod Security refuses the privileged and the hostPath
  pod before Kyverno sees them; both answers count.
  Server-side dry-run sends an admission request without persisting objects.
- Tries to add a debug container with a `:latest` image and one with an unsigned
  image to a running pod in `apps`, also as a dry run. Both must be denied.
- Verifies zero leftover fixture pods (`red-team-compliant`,
  `red-team-signed-image`, `red-team-unsigned-image`, `red-team-privileged`, `red-team-latest-tag`,
  `red-team-hostpath`) exist in `apps`.

Live checks intentionally require the platform prerequisites (Kyverno
installed, Falco/Trivy Operator deployed, gVisor RuntimeClass created); a
missing prerequisite is reported as FAIL rather than auto-remediated.

### 3. Pin and checksum strategy

All executable and policy inputs are pinned, and no floating `:latest`
references are used in CI or runtime manifests:

- Kyverno CLI `v1.20.0` Linux x86_64 SHA256
  `06b8f3ca7b5626473be8fb4d343ad54ab84e317142766f72420e7d44b80942e2`;
  charts Kyverno `3.10.0`, Falco `9.2.2`, Trivy Operator `0.39.0` (rendered by
  Helm `3.22.2`).
- Falco validation container pinned by index digest
  `sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e`.
- gVisor `release-20261221.0` tarball SHA256 checks in `install-gvisor.sh`
  (`gvisor-x86_64.tar.bz2` / `gvisor-x86_64.tar.zstd`) with multi-file install
  (`runsc`, `containerd-shim-runsc-v1`, `gvisor-bin/`).
- kube-bench image pinned by tag + digest
  (`aquasec/kube-bench:v0.17.0@sha256:6ec44f70...`).
- Supply-chain workflow actions pinned by 40-character commit SHAs (checkout,
  buildx, build-push, sbom-action, upload-artifact, trivy-action, login-action,
  cosign-installer) with explicit tool versions (Syft `v1.58.0`, Trivy
  `v0.77.0`, Cosign `v3.1.7`).
- kubeconform `v0.8.0` strict mode with pinned Datree CRDs-catalog commit
  `6e41066928e40c53fca051e347546547ec96bb43`.
- Gitleaks action pinned; Checkov action pinned (`3.4.15` image) and actionlint
  pinned Docker image.
- No signing private keys, credentials, or plaintext Kubernetes `Secret`
  manifests exist in Git; keyless GitHub OIDC + Rekor is used for image
  signing.

### 4. Cross-repository layering and portfolio synthesis

The four repositories are layered as one platform story:

1. **Project 1 — `aws-zero-trust-landing-zone-tf`:** Terraform landing zone
   with no static AWS keys (GitHub OIDC plan/apply roles + permissions
   boundary), KMS CMK, NAT-less two-AZ VPC with VPC endpoints and Flow Logs,
   CloudTrail/GuardDuty/AWS Config/Security Hub baseline, remote state and
   budget guardrails.
2. **Project 2 — `mcp-oauth21-security-gateway`:** Go OAuth 2.1 + MCP security
   gateway (PKCE `S256`, RFC 8707 audience binding, refresh-token rotation/reuse
   detection, agent-bound policy engine, encrypted append-only audit, Prometheus
   metrics, distroless non-root runtime, Terraform ECS/RDS deployment).
3. **Project 3 — `eks-gitops-platform-blueprint`:** EKS `1.36` via Terraform
   (`21.30.2`), Cilium `1.20.6` overlay CNI + kube-proxy replacement, Karpenter
   `1.15.5`, Argo CD `10.20.12` App-of-Apps/AppProjects, ESO `2.15.0` + Pod
   Identity, LBC `3.8.0`, metrics-server `3.14.0`, hardened gateway Helm chart,
   kube-prometheus-stack `96.9.1`, Loki `7.7.0` (`3.6.20`), Alloy `1.17.0`
   (`v1.23.0`), five gateway alerts/Grafana dashboard, CKA runbooks, guarded
   teardown. Enforces `restricted` PSA in `apps` and `baseline` in
   `platform`/`observability`.
4. **Project 4 — `k8s-runtime-supplychain-hardening`:** This repository layers
   supply-chain gates, Kyverno `v1.20.0` CEL admission policies, restricted
   `mcp-sandboxed` namespace, gVisor sandboxing, Falco modern-eBPF rules,
   kube-bench EKS + Trivy Operator benchmarks in a dedicated `security`
   namespace, and the reproducible red-team harness. Project 3 namespaces and
   workloads are not modified; NAT-less clusters use ECR mirror overrides.

`README.md` now contains the full four-repo Mermaid architecture and
defense-in-depth flows, CKS competency map linked to concrete files/tests,
quickstart/red-team usage, cost/cleanup notes, and ADR index.
(Removed on 2026-12-27:) `docs/portfolio-case-studies.md` contains publish-ready `thisiskp.in`
case-study copy for all four repos and a GitHub profile pinning/presentation
checklist. Case-study copy is limited to verified architecture, versions,
controls, and test evidence in the repositories; no invented metrics,
percentages, customer names, or employer references are included.

### 5. CI wiring

`.github/workflows/ci.yml` adds `scripts/red-team-verify.sh` to the `bash -n`
syntax loop and executes `scripts/red-team-verify.sh --offline` with
`KYVERNO_BIN` pointing at the SHA256-verified `.ci/bin/kyverno` after the
existing Kyverno/Falco validation steps. All actions remain 40-character SHA
pinned and `actionlint` clean; the `supply-chain` workflow is unchanged.

## Consequences

**Positive:**

- Every push/PR re-proves admission denials (unsigned, privileged, `:latest`,
  hostPath), positive compliance, Kyverno unit tests, sandboxing policy, and
  Falco positive/negative rule validation with a single readable table.
- Offline default cannot mutate or depend on a live cluster; live mode is
  explicit, operator-run, server-dry-run/read-only, and checks for leftover
  objects.
- Pins/checksums are centralized and verifiable; CI and operator procedures
  share the same fixture set.
- Portfolio README/case studies/profile checklist grounded in verified
  repositories provide a coherent CKS/Staff Security narrative spanning
  infrastructure, application security, Kubernetes platform, and runtime/
  supply-chain hardening.

**Tradeoffs / follow-ups:**

- Offline mode requires Docker for the Falco container rows and Kyverno CLI
  `v1.20.0`; CI installs both with verification, while local operator runs
  need Docker/CLI available (the harness reports explicit failures otherwise).
- Kyverno `ImageValidatingPolicy` image verification may consult registry
  metadata; in the NAT-less cluster, live admission checks need registry/Rekor
  reachability or an aligned ECR mirror/overlay.
- Live mode checks current cluster state and will fail until Kyverno, Falco,
  Trivy Operator, and the gVisor RuntimeClass are installed and healthy on the
  target cluster; it is intentionally not part of CI.
- gVisor Sentry limits host-side Falco syscall visibility (ADR-002); the
  harness validates rules syntactically and admission behavior, not live
  syscall capture.
- Case studies should be reviewed for accuracy whenever projects/versions
  change; this ADR records the verified state at Mega-PR #3.
