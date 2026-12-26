# k8s-runtime-supplychain-hardening

[![CI](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/ci.yml/badge.svg)](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/ci.yml)
[![Supply Chain](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/supply-chain.yml/badge.svg)](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/supply-chain.yml)

CKS + Staff/Lead Security blueprint for Kubernetes **supply-chain verification,
admission policy, gVisor sandboxing, runtime detection, and CIS EKS
compliance**. This is the fourth project in a four-repository portfolio and
layers directly onto the first three:

1. [aws-zero-trust-landing-zone-tf](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf) — Terraform zero-trust AWS landing zone (GitHub OIDC roles, KMS CMK, NAT-less two-AZ VPC, VPC endpoints, CloudTrail/GuardDuty/AWS Config/Security Hub, remote state, budgets).
2. [mcp-oauth21-security-gateway](https://github.com/kpdagrt22/mcp-oauth21-security-gateway) — Go OAuth 2.1 + MCP security gateway (PKCE S256, RFC 8707 audience binding, rotating refresh tokens, agent policy engine, encrypted audit trail, Prometheus metrics, distroless runtime, ECS/RDS deployment).
3. [eks-gitops-platform-blueprint](https://github.com/kpdagrt22/eks-gitops-platform-blueprint) — EKS `1.36` Terraform foundation + Cilium `1.20.6` + Karpenter `1.15.5` + Argo CD `10.20.12` + ESO `2.15.0` + gateway Helm chart + kube-prometheus-stack/Loki/Alloy observability + CKA runbooks + guarded teardown.
4. **k8s-runtime-supplychain-hardening (this repository)** — keyless supply-chain pipeline, Kyverno `v1.20.0` CEL admission policies, gVisor `runsc` sandboxing, Falco modern-eBPF rules, kube-bench EKS + Trivy Operator compliance benchmarks, and a reproducible red-team verification harness.

## Four-Repository Architecture

```mermaid
flowchart TB
  subgraph P1["Project 1 - aws-zero-trust-landing-zone-tf"]
    P1TF["Terraform landing zone<br/>GitHub OIDC roles + KMS CMK<br/>NAT-less 2-AZ VPC 10.20.0.0/16<br/>VPC endpoints + remote state + budgets"]
    P1SEC["CloudTrail + GuardDuty<br/>AWS Config + Security Hub"]
  end

  subgraph P2["Project 2 - mcp-oauth21-security-gateway"]
    GW["Go OAuth 2.1 + MCP gateway<br/>PKCE S256 + RFC 8707<br/>policy engine + encrypted audit<br/>:8080 public / :9090 metrics"]
  end

  subgraph P3["Project 3 - eks-gitops-platform-blueprint"]
    EKS["EKS 1.36 + AL2023<br/>Cilium 1.20.6 overlay CNI<br/>Karpenter 1.15.5 NodePools"]
    GIT["Argo CD App-of-Apps + ESO 2.15.0<br/>LBC 3.8.0 + metrics-server 3.14.0"]
    OBS["kube-prometheus-stack 96.9.1<br/>Loki 7.7.0 + Alloy 1.17.0<br/>dashboard + 5 gateway alerts"]
    GWCHART["Gateway Helm chart<br/>apps namespace restricted PSA<br/>65532:65532 read-only rootfs"]
  end

  subgraph P4["Project 4 - k8s-runtime-supplychain-hardening"]
    SC["Supply chain pipeline<br/>Syft SPDX SBOM -> Trivy CRITICAL<br/>Cosign keyless OIDC + Rekor"]
    KYV["Kyverno v1.20.0 CEL policies<br/>unsigned / latest / privileged / hostPath<br/>restricted mcp-sandboxed namespace"]
    GV["gVisor runsc sandboxing<br/>AL2023 containerd 2.x + nodeadm<br/>RuntimeClass gvisor"]
    FALCO["Falco 0.45.2 modern eBPF<br/>custom MCP runtime rules<br/>security namespace"]
    BENCH["kube-bench v0.17.0 eks-1.8.0<br/>Trivy Operator 0.39.0 eks-cis-1.4<br/>compliance report template"]
    RT["Red-team harness<br/>offline Kyverno + Falco checks<br/>live server-side dry-run"]
  end

  P1TF --> EKS
  P1TF --> GW
  P1SEC --> EKS
  GW --> GWCHART
  GIT --> GWCHART
  GIT --> OBS
  EKS --> GIT
  SC -->|"signed digest"| GWCHART
  SC -->|"signed image"| GV
  KYV -->|"admit / deny"| GWCHART
  KYV -->|"admit / deny"| GV
  GV -->|"sandboxes untrusted agent"| GW
  FALCO -->|"detects gateway abuse"| GWCHART
  BENCH -->|"audits EKS posture"| EKS
  RT -->|"verifies"| KYV
  RT -->|"verifies"| FALCO
  RT -->|"verifies"| GV
  RT -->|"verifies"| BENCH
```

### Supply-chain flow (`supply-chain/`, `.github/workflows/supply-chain.yml`)

```mermaid
flowchart LR
  A["Build demo image<br/>Go 1.27.5 builder -> distroless nonroot<br/>UID 65532 / port 8080"] --> B["Syft v1.58.0<br/>SPDX JSON SBOM<br/>uploaded as artifact"]
  B --> C["Trivy v0.77.0<br/>image + config scans<br/>exit 1 on CRITICAL"]
  C --> D{"Trusted main/tag push?"}
  D -->|"no - pull request"| E["Build + SBOM + scan only<br/>no push, no signing"]
  D -->|"yes"| F["Push GHCR image by commit SHA<br/>never :latest"]
  F --> G["Cosign v3.1.7 keyless<br/>GitHub OIDC cosign sign --yes"]
  G --> H["Strict cosign verify<br/>exact workflow identity + issuer<br/>Rekor threshold 1"]
```

### Runtime defense-in-depth flow

```mermaid
flowchart LR
  subgraph SC["Supply chain"]
    IMG["Signed image + SPDX SBOM<br/>CRITICAL vulnerability gate"]
  end
  subgraph ADM["Admission"]
    POL["Kyverno CEL policies<br/>ValidatingPolicy + ImageValidatingPolicy"]
    PSA["Pod Security Standards<br/>apps + mcp-sandboxed restricted<br/>security privileged for node tools"]
  end
  subgraph RUN["Runtime"]
    GVS["gVisor Sentry sandbox<br/>NetworkPolicy default-deny<br/>IMDS 169.254.169.254 blocked"]
    FLC["Falco modern eBPF<br/>shell spawn / secret read / IMDS"]
  end
  subgraph EVID["Evidence"]
    KBB["kube-bench EKS 1.8.0"]
    TRV["Trivy Operator eks-cis-1.4<br/>vuln / config / RBAC / SBOM reports"]
    RPT["Red-team harness +<br/>compliance report template"]
  end
  IMG --> POL
  POL --> PSA
  PSA --> GVS
  GVS --> FLC
  KBB --> RPT
  TRV --> RPT
  FLC --> RPT
```

## Status and Repository Layout

All implementation Mega-PRs are delivered:

- **Supply-chain and Kyverno admission policies:** keyless SBOM/scan/sign
  workflow, Kyverno `v1.20.0`/chart `3.10.0` native CEL policies and tests,
  restricted baseline, CI, ADR-001. (Kyverno 1.20 removed legacy
  `ClusterPolicy`/`verifyImages` execution, so the approved `v1.20.0` pin uses
  `policies.kyverno.io/v1beta1` `ValidatingPolicy` + `ImageValidatingPolicy`;
  see ADR-001.)
- **Runtime security and benchmarks:** gVisor AL2023 sandboxing, Falco
  `9.2.2`/`0.45.2` modern-eBPF values + custom rules, `security` namespace,
  kube-bench `v0.17.0` EKS Job, Trivy Operator `0.39.0` values, compliance
  report template, ADR-002.
- **Final hardening and synthesis:** offline + live red-team harness,
  four-repo README/CKS map, `thisiskp.in` case-study copy + GitHub profile
  checklist, ADR-003.

```text
charts/workload-policies/         Helm chart with the Kyverno policies: report first, block when you say so
policies/                         Settings of this repository for the policies and for Kyverno, tests, restricted namespace
supply-chain/                     Demo app (Go/distroless), reference Kubernetes manifest, local SBOM/scan/verify scripts, workflow docs
sandboxing/                       gVisor RuntimeClass, AL2023 containerd 2.x/nodeadm setup + installer, sandboxed MCP pod, NetworkPolicy, policy test
falco-rules/                      Custom MCP runtime rules, invalid negative fixture, Falco chart 9.2.2 values, docs
benchmarks/                       kube-bench v0.17.0 EKS Job, Trivy Operator 0.39.0 values, security namespace, compliance report template
scripts/                          what-would-break.sh for a running cluster; test-policies.sh, validate-k8s.sh and red-team-verify.sh for CI
docs/adr/                         ADR-001 supply chain/admission, ADR-002 runtime/sandboxing/benchmarks, ADR-003 red-team/portfolio
docs/portfolio-case-studies.md    thisiskp.in case-study copy + GitHub profile pinning/presentation checklist
tests/cluster/                    Starts a throwaway cluster, installs everything, attacks it (CI job `cluster`)
.github/workflows/                ci.yml (static + red-team offline, red-team on a real cluster), supply-chain.yml (reusable/triggered SBOM/scan/sign/verify)
```

### Verified tool and chart pins

| Area | Pin |
| --- | --- |
| Kyverno | CLI `v1.20.0` (Linux SHA256 `06b8f3ca...`); chart `3.10.0`; policies `policies.kyverno.io/v1beta1` |
| Supply chain | Syft `v1.58.0`; Trivy `v0.77.0`; Cosign `v3.1.7`; Actions pinned by 40-char commit SHAs (`checkout`, `docker/setup-buildx-action`, `docker/build-push-action`, `anchore/sbom-action`, `actions/upload-artifact`, `aquasecurity/trivy-action`, `docker/login-action`, `sigstore/cosign-installer`) |
| Sandboxing | gVisor `release-20261221.0` (`runsc`, `containerd-shim-runsc-v1`, `gvisor-bin/`; AL2023 containerd 2.x `version = 3`) |
| Runtime detection | Falco chart `9.2.2` / Falco `0.45.2`, container `falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e` |
| Benchmarks | kube-bench `v0.17.0` (`aquasec/kube-bench:v0.17.0@sha256:6ec44f70...`, benchmark `eks-1.8.0`); Trivy Operator chart `0.39.0` (`trivy:0.77.0`, `eks-cis-1.4` + PSS specs) |
| Static validation | Helm `3.22.2`; kubeconform `v0.8.0` strict with Datree CRDs-catalog `6e41066928e40c53fca051e347546547ec96bb43`; Checkov `3.4.15`; yamllint `1.38.0`; actionlint `1.7.12`; Gitleaks `8.30.1` |

## CKS Competency Map

| CKS domain | Verified implementation | Evidence / tests |
| --- | --- | --- |
| **Cluster Hardening** | Kyverno `ValidatingPolicy` + `ImageValidatingPolicy`; `restricted` PSA for `apps`/`mcp-sandboxed`; isolated privileged `security` namespace for node-level tools; webhook excludes `kube-system`/`security`; RBAC/AppProject boundaries in Project 3 | `charts/workload-policies`, `policies/namespaces/restricted-baseline.yaml`, `policies/kyverno-values.yaml`, `benchmarks/security-namespace.yaml`, `scripts/test-policies.sh` (101 checks), red-team fixtures under `policies/tests/red-team/` |
| **Supply Chain Security** | Distroless non-root demo image; Syft SPDX JSON SBOM artifact; Trivy image + config `CRITICAL` gates; keyless Cosign GitHub OIDC signing + strict Rekor verification on trusted `main`/tags; scoped `ImageValidatingPolicy` (GitHub OIDC identity + Rekor + digest mutation) | `supply-chain/demo-app/Dockerfile`, `.github/workflows/supply-chain.yml`, `charts/workload-policies/templates/policies/verify-signatures.yaml`, `scripts/red-team-verify.sh` unsigned-image fixture, live `main` Supply Chain run (signed digest + Rekor verification) |
| **Runtime Security** | Falco `0.45.2` chart `9.2.2`, modern eBPF driver, `leastPrivileged: true`, loader disabled, `falcoctl` pulls disabled for NAT-less VPC; self-contained custom rules for gateway shell spawn, sensitive secret file read, IMDS `169.254.169.254` outbound connection; positive + negative `falco --validate` CI checks | `falco-rules/mcp-runtime-rules.yaml`, `falco-rules/tests/invalid-rule.yaml`, `falco-rules/values.yaml`, `.github/workflows/ci.yml` Falco validation step, `scripts/red-team-verify.sh` Falco rows |
| **Sandboxing** | gVisor `release-20261221.0` `RuntimeClass` (`runsc`); AL2023 containerd 2.x `version = 3` nodeadm inline TOML / `/etc/eks/nodeadm.d/` drop-in + SHA256-verified multi-file installer; hardened untrusted MCP agent pod (`65532:65532`, read-only rootfs, drop ALL, RuntimeDefault seccomp, Karpenter toleration); default-deny NetworkPolicy blocking IMDS | `sandboxing/runtimeclass-gvisor.yaml`, `sandboxing/eks-al2023/*`, `sandboxing/mcp-agent-pod.yaml`, `sandboxing/networkpolicy.yaml`, `sandboxing/tests` (4 tests), `scripts/validate-k8s.sh` |
| **Compliance & Evidence** | Pinned kube-bench `v0.17.0` EKS Job with `--benchmark eks-1.8.0`; Trivy Operator `0.39.0` (`trivy:0.77.0`) with `eks-cis-1.4`, `k8s-pss-baseline-0.1`, `k8s-pss-restricted-0.1`, `infraAssessmentScannerEnabled: false`; compliance report template with inherited AWS-control handling; reproducible red-team harness offline + live `--dry-run=server`/read-only checks | `benchmarks/kube-bench-eks-job.yaml`, `benchmarks/trivy-operator-values.yaml`, `benchmarks/compliance-report-template.md`, `benchmarks/README.md`, `scripts/red-team-verify.sh`, `.github/workflows/ci.yml` |

Supporting CKS exam domains are covered across the portfolio: cluster
architecture/installation/configuration (Projects 1, 3, 4 nodeadm/gVisor),
workloads and scheduling (Project 3 Karpenter NodePools, PDB/HPA, tolerations;
Project 4 sandboxed pod), services and networking (Project 3 Cilium/NetworkPolicy,
Project 4 IMDS-blocking NetworkPolicy), storage (hostPath denial, read-only
rootfs, Project 3 emptyDir/RDS backup runbook), and troubleshooting (Project 3
CKA runbooks 01-03 plus Project 4 live red-team checks).

## Quickstart and Red-Team Verification

### Prerequisites

- `helm` `3.22.2`, Docker (for kubeconform/Falco/Trivy validation), `bash`.
- Kyverno CLI `v1.20.0` (CI installs after SHA256 verification into
  `.ci/bin/kyverno`; locally set `KYVERNO_BIN` or add `kyverno` to `PATH`).
- Optional for `--live`: `kubectl` with kubeconfig for the Project 3 cluster
  and the Project 4 components installed (Kyverno, Falco, Trivy Operator,
  gVisor RuntimeClass).

### Offline verification (no cluster required)

```bash
# Helm lint/template + strict kubeconform for kyverno 3.10.0, falco 9.2.2,
# trivy-operator 0.39.0 and all raw manifests
bash scripts/validate-k8s.sh

# Policy and sandboxing tests
bash scripts/test-policies.sh

# Full offline red-team harness: Kyverno apply fixtures + unit tests + pinned
# Falco --validate positive/negative + PASS/FAIL summary table
bash scripts/red-team-verify.sh --offline
```

Offline harness expectations: unsigned image denied by
`verify-signatures-demo-app`, in a container and in a volume, image from another
registry denied by `allowed-registries`, signed image accepted, privileged pod denied by `disallow-privileged`,
`:latest` denied by `disallow-latest-tag`, in a pod and in a Deployment, hostPath denied by
`disallow-hostpath`, compliant hardened pod accepted, unit tests pass, Falco
custom rules validate (`Ok`) and invalid fixture rejected (`Invalid`). Any
failure exits non-zero and fails CI.

### Live red-team verification (operator workstation)

```bash
bash scripts/red-team-verify.sh --live
```

Uses server-side dry runs on the red-team fixtures (seven expected admission
denials, each for the right reason, + two accepted pods), tries to add a
`:latest` and an unsigned debug container to a running pod in `apps` (also a dry
run, both must be denied), and does read-only checks for
Kyverno policies, Falco DaemonSet/rules ConfigMap, Trivy Operator
`ClusterComplianceReport/eks-cis-1.4`, and `RuntimeClass/gvisor` handler
`runsc`; confirms zero fixture pods persist in `apps`.

### Full test on a throwaway cluster (also in CI)

The `cluster` job in CI starts a real cluster (k3s `1.36`) with gVisor, installs
everything below, and attacks it. Besides the live checks above, it breaks into
a stand-in for the gateway and into a sandboxed agent:

- Workloads that break the rules run before the policies are installed. The
  policies first only report, and `scripts/what-would-break.sh` lists each of them.
  Then the policies block and everything restarts: only the workloads that were
  not on the list come back.
- Kyverno crashes. Only the namespaces with policies notice, and the way out in the
  guide works.
- A second team gets its own policies, with images from other builders. They are
  signed with a public key or by the Kubernetes project.
- The sandboxed agent reaches the gateway and DNS, but not the metadata service
  `169.254.169.254` and not the Kubernetes API.
- Falco reports a shell in the gateway, a read of its service account token, and
  a connection to the metadata service.

To run it yourself, use an empty Linux virtual machine (amd64, systemd) with
`helm` and `kubectl`:

```bash
sudo bash tests/cluster/start-k3s.sh
KUBECONFIG=/etc/rancher/k3s/k3s.yaml bash tests/cluster/run.sh
```

### Install components on the Project 3 cluster (operator procedure)

```bash
kubectl apply -f benchmarks/security-namespace.yaml

# Kyverno 3.10.0 / v1.20.0 (values document ECR mirror overrides)
helm repo add kyverno https://kyverno.github.io/kyverno
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 \
  --namespace security --values policies/kyverno-values.yaml --wait
kubectl apply -f policies/namespaces/restricted-baseline.yaml
helm upgrade --install workload-policies charts/workload-policies \
  --namespace security --values policies/workload-policies-values.yaml

# Falco 9.2.2 (create ConfigMap from repo-managed custom rules first)
kubectl -n security create configmap falco-mcp-runtime-rules \
  --from-file=mcp-runtime-rules.yaml=falco-rules/mcp-runtime-rules.yaml \
  --dry-run=client -o yaml | kubectl apply -f -
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm upgrade --install falco falcosecurity/falco --version 9.2.2 \
  --namespace security --values falco-rules/values.yaml

# gVisor RuntimeClass, sandboxed pod, NetworkPolicies (nodes need AL2023 installer)
kubectl apply -f sandboxing/runtimeclass-gvisor.yaml
kubectl apply -f sandboxing/networkpolicy.yaml
kubectl apply -f sandboxing/mcp-agent-pod.yaml

# Benchmarks (see benchmarks/README.md for Trivy Operator Helm install)
kubectl apply -f benchmarks/kube-bench-eks-job.yaml
```

**NAT-less VPC note:** Project 3 has no NAT Gateway and only ECR/S3/listed
interface endpoints. Mirror `reg.kyverno.io/kyverno/*:v1.20.0`,
`docker.io/falcosecurity/falco:0.45.2`, `aquasec/kube-bench:v0.17.0`,
`aquasec/trivy:0.77.0` (+ `trivy-db`/`trivy-java-db`), and gVisor release
artifacts into ECR/S3 or a custom AMI; ECR override examples are in
`policies/kyverno-values.yaml`, `falco-rules/values.yaml`,
`benchmarks/trivy-operator-values.yaml`, and `sandboxing/README.md`.

**Which images can start:** only images from `ghcr.io/kpdagrt22` and
`registry.k8s.io`. Of these, the images of this repository
(`ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening`) also need a signature; the
others are not checked for one. To allow or check more images, change
`policies/workload-policies-values.yaml`.

Falco host-side syscall visibility into gVisor Sentry sandboxes is limited;
pair gVisor with admission policy, NetworkPolicy, and IMDSv2 hop limits (see
ADR-002).

## Cost and Cleanup

- **Repository/CI:** no persistent infrastructure is created by this repo's
  CI. GitHub Actions runs `ci` (static + offline red-team), `cluster` (a
  throwaway cluster on the CI runner) and `supply-chain`
  (PR build/scan; trusted `main`/tag push + keyless sign/verify).
- **Cluster footprint:** Project 4 adds small Kyverno controllers, one Falco
  DaemonSet (`leastPrivileged` modern eBPF, ~small CPU/memory per node),
  short-lived Trivy Operator scan Jobs, a one-shot kube-bench Job, and optional
  gVisor sandbox nodes. Most platform cost comes from the Project 3 EKS/RDS/
  Karpenter stack; see the Project 3 README for cost drivers (no NAT Gateway,
  no external log SaaS, emptyDir observability storage).
- **ECR mirroring:** mirroring images/databases to ECR incurs small storage
  and request charges; avoid pulling public registries over the internet.
- **Cleanup commands:**
  ```bash
  kubectl delete job -n security kube-bench-eks --ignore-not-found
  kubectl delete -f sandboxing/mcp-agent-pod.yaml --ignore-not-found
  kubectl delete -f sandboxing/networkpolicy.yaml --ignore-not-found
  kubectl delete -f sandboxing/runtimeclass-gvisor.yaml --ignore-not-found
  helm uninstall trivy-operator -n security || true
  helm uninstall falco -n security || true
  helm uninstall kyverno -n security || true
  # For full lab teardown (after deleting any sandbox NodePool/NodeClaims):
  CONFIRM_TEARDOWN=destroy-eks-gitops-platform bash ../eks-gitops-platform-blueprint/scripts/teardown.sh
  ```
  Project 4 CI never runs `terraform apply/destroy` and never uses a cluster other
  than its own throwaway one.

## Verification Snapshot (CI and local)

- `bash scripts/validate-k8s.sh`: Kyverno `3.10.0` 79 rendered (57 valid, 22
  CRD envelopes skipped); Falco `9.2.2` 3 valid; Trivy Operator `0.39.0` 32
  rendered (20 valid, 12 CRD envelopes skipped); the policies and the raw manifests are
  all valid; 0 invalid/errors.
- `scripts/test-policies.sh`: 19 checks of the chart, 77 tests in
  `policies/tests` and 5 in `sandboxing/tests` pass.
- `falco --validate` pinned container: `mcp-runtime-rules.yaml: Ok`;
  `tests/invalid-rule.yaml: Invalid`.
- `trivy config --exit-code 1 --severity CRITICAL .`: 15 targets, 0
  misconfigurations.
- `checkov -d . --framework kubernetes`: 254 passed, 0 failed, 12 skipped
  (11 documented inline skips for the node-level kube-bench Job, 1 documented
  demo image-tag skip).
- `falco-rules/tests/detect.sh`: 5 expected alerts raised on the kernel of the CI
  runner, none for another address.
- `tests/cluster/run.sh` on k3s `1.36` in CI: all 16 live red-team checks and all
  36 other checks pass. This covers Kyverno,
  Falco, gVisor and the NetworkPolicies together. Of Trivy Operator it only checks
  that it starts; kube-bench does not run there.
- `scripts/red-team-verify.sh --offline`: 9 Kyverno `apply` checks + 2
  Kyverno unit test rows + 2 Falco validation rows all PASS (13 passed, 0
  failed in CI).
- `scripts/red-team-verify.sh --live`, admission checks: all PASS on 25 Dec 2026
  on a throwaway k3s `1.35` cluster with Kyverno chart `3.10.0`, and since then in
  CI. Not yet run on EKS.
- `yamllint`, `actionlint`, `bash -n`, Gitleaks, and kubeconform strict all
  exit 0; no plaintext secrets or Kubernetes `Secret` manifests are committed.

## Documentation and ADRs

- [ADR-001: Supply-Chain Pipeline and Kyverno Admission Policies](docs/adr/ADR-001-supply-chain-and-admission-policies.md)
- [ADR-002: Runtime Security, gVisor Sandboxing, and Compliance Benchmarks](docs/adr/ADR-002-runtime-security-sandboxing-and-benchmarks.md)
- [ADR-003: Offline-First Red-Team Verification and Portfolio Synthesis](docs/adr/ADR-003-red-team-verification-and-portfolio-synthesis.md)
- [Portfolio Case Studies (`thisiskp.in` copy + GitHub profile checklist)](docs/portfolio-case-studies.md)
- [Policies: the chart](charts/workload-policies/README.md) and [from reporting to blocking](docs/from-reporting-to-blocking.md)
- [Policies of this project, and their tests](policies/README.md)
- [Supply-chain guide](supply-chain/README.md)
- [Sandboxing guide](sandboxing/README.md) and [AL2023 setup](sandboxing/eks-al2023/README.md)
- [Falco rules guide](falco-rules/README.md)
- [Benchmarks and compliance guide](benchmarks/README.md)

## Related Projects

- [aws-zero-trust-landing-zone-tf](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf) — Project 1: zero-trust AWS landing zone.
- [mcp-oauth21-security-gateway](https://github.com/kpdagrt22/mcp-oauth21-security-gateway) — Project 2: OAuth 2.1 + MCP security gateway.
- [eks-gitops-platform-blueprint](https://github.com/kpdagrt22/eks-gitops-platform-blueprint) — Project 3: EKS GitOps platform, gateway chart, observability, and CKA runbooks.

## License

Apache License 2.0. See [LICENSE](LICENSE). Report vulnerabilities privately per
[SECURITY.md](SECURITY.md).
