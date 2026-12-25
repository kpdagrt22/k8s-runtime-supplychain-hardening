# Portfolio Case Studies and GitHub Profile Checklist

Publish-ready `thisiskp.in` case-study copy for the four flagship repositories
plus a GitHub profile pinning and presentation checklist. Everything below is
grounded in verified repository contents, pinned versions, and test/CI
evidence; no invented metrics, percentages, employer references, or customer
details are included. Update the copy whenever repository versions or evidence
change.

---

## Case Study 1 — AWS Zero-Trust Landing Zone in Terraform

**Repository:** [kpdagrt22/aws-zero-trust-landing-zone-tf](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf)
**Suggested `thisiskp.in` slug:** `/case-studies/aws-zero-trust-landing-zone`

### The problem

How do you bootstrap AWS for secure delivery without committing long-lived
credentials, enabling implicit network paths, or creating a foundation too
expensive to keep for a lab? Teams need a Terraform baseline that enforces
least privilege at the CI boundary, keeps private workloads private, provides
audit and detection coverage, and can be torn down deterministically.

### Architecture

```text
bootstrap/                 S3 remote state (versioned, SSE-S3, TLS-only) + DynamoDB lock table
live/foundation/           GitHub Actions OIDC plan/apply roles, permissions boundary, AWS Budgets
live/dev/                  KMS CMK + two-AZ VPC (no NAT) + VPC endpoints + Flow Logs
modules/                   iam-oidc, budgets, kms, vpc, security-baseline
```

**Key controls**

- **OIDC-only AWS access:** GitHub Actions assumes short-lived roles through an
  OIDC provider; there are no IAM users or static access keys. Plan and apply
  roles are split, and the apply role trusts only the repository's `main`
  branch with explicit `sub`/`aud` conditions.
- **Permissions boundary:** an explicit allow/deny boundary constrains what the
  delivery roles can do and blocks actions that could disable audit/detection
  or take over account-level controls.
- **Private-by-default network:** two Availability Zones, private subnets with
  no NAT Gateway, S3 gateway and STS/ECR interface endpoints, a locked default
  security group, HTTPS-only endpoint rules, no SSH ingress, and no
  `0.0.0.0/0` ingress. VPC Flow Logs are KMS-encrypted.
- **KMS and audit baseline:** a rotating KMS CMK protects logs and data;
  multi-region CloudTrail with log-file validation, GuardDuty, AWS Config, and
  Security Hub (CIS and AWS Foundational Security Best Practices standards)
  provide audit, posture, and threat detection.
- **Change control:** CI runs Gitleaks, Terraform formatting and validation,
  TFLint, and Checkov with `soft_fail: false`; workflows never apply
  Terraform automatically. The operator runs reviewed plans/applies from a
  workstation, and the dev lab is destroyed after each session.

### What this demonstrates

Terraform module composition, remote state and locking, OIDC federation,
least-privilege IAM boundaries, network isolation without NAT, encryption and
audit baselines, cost guardrails, and CI policy gates.

### Links

- Repository and Terraform modules: <https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf>
- Architecture decisions and security baseline details are in the repository
  README and `docs/`.

---

## Case Study 2 — OAuth 2.1 + MCP Security Gateway in Go

**Repository:** [kpdagrt22/mcp-oauth21-security-gateway](https://github.com/kpdagrt22/mcp-oauth21-security-gateway)
**Suggested `thisiskp.in` slug:** `/case-studies/mcp-oauth21-security-gateway`

### The problem

Model Context Protocol (MCP) servers expose tool-calling capabilities to
agents, which introduces hard questions: how do agents authenticate with OAuth
2.1, how do tokens stay bound to the intended tool endpoint, how do you stop a
stolen refresh token from being reused, and how do you enforce per-agent and
per-tool permissions with an auditable trail? A plain reverse proxy is not
enough.

### Architecture

A clean-room Go service packaged as a distroless, non-root container
(`65532:65532`) with a public HTTP listener on `:8080` and a dedicated metrics
listener on `:9090`. The gateway runs with PostgreSQL for persistent state and
audit records, or an in-memory store for local development.

**Key controls**

- **OAuth 2.1 with mandatory PKCE `S256`:** authorization code flow with PKCE
  and explicit issuer/audience configuration. RFC 8707 audience binding ties
  tokens to the intended resource.
- **Rotating refresh tokens with reuse detection:** refresh tokens rotate on
  use; replay of an old refresh token revokes the token family and fails
  closed.
- **Bound agent identities and tool policy:** agents are bound to
  issuer/subject/client/audience identity; a policy engine maps agents to
  scopes, roles, and attributes and evaluates per-tool rules with explicit
  deny-overrides-allow semantics and rate limits.
- **Guardrails and redaction:** request/response validation and argument/result
  guardrails redact or drop configured fields before upstream or audit
  persistence.
- **Encrypted append-only audit:** audit events are wrapped with a trace key
  encryption key (KEK) and persisted to PostgreSQL; key material is validated as
  exact-length base64url material and fails startup when invalid.
- **Observability and runtime hardening:** bounded Prometheus metrics live only
  on `:9090` (public `:8080/metrics` returns `404`), `/healthz` and `/readyz`
  probes support Kubernetes, OpenTelemetry tracing is optional, and the
  distroless runtime has no shell and zero AWS task-role permissions in the
  deployment reference.

### Deployment reference

Terraform under `deploy/terraform/` targets private subnets in the Project 1
landing zone with ECS Fargate, RDS PostgreSQL 16, AWS Secrets Manager,
HTTPS-only ALB, WAF, CloudWatch Logs, and no ECS Exec. The Go build uses
`golang:1.27.5-bookworm` in a multi-stage Dockerfile and publishes
`gcr.io/distroless/static-debian12:nonroot`.

### Links

- Repository: <https://github.com/kpdagrt22/mcp-oauth21-security-gateway>
- API, OAuth/MCP sequence, threat model, observability, and deployment
  references are in the repository README and `docs/`.

---

## Case Study 3 — EKS GitOps Platform Blueprint

**Repository:** [kpdagrt22/eks-gitops-platform-blueprint](https://github.com/kpdagrt22/eks-gitops-platform-blueprint)
**Suggested `thisiskp.in` slug:** `/case-studies/eks-gitops-platform-blueprint`

### The problem

Running the Project 2 gateway on AWS needs more than an ECS deployment
reference. It needs a Kubernetes platform that is reproducible from Git,
works in a NAT-less VPC, enforces least-privilege GitOps boundaries, ships the
gateway workload securely, and gives an operator real observability and
runbooks for cluster operations.

### Architecture

A three-Mega-PR build:

1. **EKS foundation (Terraform):** EKS `1.36` via
   `terraform-aws-modules/eks/aws` `21.30.2`, KMS envelope encryption and
   control-plane log encryption, Pod Identity roles, a minimal managed
   bootstrap node group, VPC endpoints, private KMS-encrypted RDS PostgreSQL 16
   with forced TLS, and KMS-encrypted Secrets Manager entries (three gateway
   secrets plus a generated Grafana admin credential).
2. **GitOps platform layer:** Argo CD `10.20.12` App-of-Apps and AppProjects,
   Cilium `1.20.6` overlay CNI (`10.244.0.0/16`) with kube-proxy replacement
   and phased CNI migration toggles, Karpenter `1.15.5` Spot/On-Demand
   NodePools on AL2023 with workload taint `dedicated=workloads:NoSchedule`,
   AWS Load Balancer Controller `3.8.0`, metrics-server `3.14.0` (`v0.9.2`
   image), External Secrets Operator `2.15.0` using Pod Identity, and
   default-deny network baselines.
3. **Gateway, observability, runbooks:** a local Helm chart for the Project 2
   gateway (`65532:65532`, read-only root filesystem, dropped capabilities,
   RuntimeDefault seccomp, resource requests/limits, probes, PDB, HPA,
   ServiceMonitor, default-deny/allow NetworkPolicies, optional ALB Ingress,
   in-cluster upstream stub for the NAT-less VPC, chart-owned ESO
   `ExternalSecret`). Observability: kube-prometheus-stack `96.9.1`, Loki
   `7.7.0` (single-binary `3.6.20`, emptyDir `/var/loki`), Alloy `1.17.0`
   (`v1.23.0`, API-based pod log collection), a Grafana dashboard covering all
   six `gateway_*` metric families, and five gateway alerts (p95 latency, 5xx
   rate, OAuth rejections, MCP denials/rate limiting, audit errors). CKA
   runbooks cover etcd/control-plane backup awareness, a zero-downtime upgrade
   drill, and a pod troubleshooting playbook; `scripts/teardown.sh` is a
   guarded one-command teardown.

### Verified evidence

- Post-merge `main` CI green across the repository checks.
- `scripts/validate-k8s.sh`: 10 charts linted and rendered; strict kubeconform
  totals **353 resources found — 303 valid, 0 invalid, 0 errors, 50 skipped**
  (CRD envelopes skipped via `-skip CustomResourceDefinition`) plus **51 raw
  repository manifest resources valid** using Datree CRDs-catalog commit
  `6e41066928e40c53fca051e347546547ec96bb43`.
- Checkov: Terraform **102 passed / 0 failed / 6 skipped**; raw Kubernetes
  **1 passed / 0 failed / 0 skipped**; rendered gateway chart **182 passed /
  0 failed / 2 skipped** (documented narrow `CKV_K8S_35`/`CKV_K8S_43` skips).
- Gateway and observability manifests use no plaintext Kubernetes `Secret`
  manifests and no committed credentials.

### Links

- Repository: <https://github.com/kpdagrt22/eks-gitops-platform-blueprint>
- [Observability guide](https://github.com/kpdagrt22/eks-gitops-platform-blueprint/blob/main/platform/observability/README.md)
- [Gateway chart](https://github.com/kpdagrt22/eks-gitops-platform-blueprint/tree/main/charts/mcp-oauth21-security-gateway)
- [Runbooks](https://github.com/kpdagrt22/eks-gitops-platform-blueprint/tree/main/docs/runbooks) and [ADRs](https://github.com/kpdagrt22/eks-gitops-platform-blueprint/tree/main/docs/adr)

---

## Case Study 4 — Kubernetes Runtime and Supply-Chain Hardening (CKS)

**Repository:** [kpdagrt22/k8s-runtime-supplychain-hardening](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening)
**Suggested `thisiskp.in` slug:** `/case-studies/k8s-runtime-supplychain-hardening`

### The problem

Once a platform runs workloads, the next questions are CKS-level ones: can we
prove an image was built by our pipeline and not tampered with, do we block
unsafe pods before they schedule, can we isolate untrusted agent/tool code from
the host kernel, would we detect gateway abuse at runtime, and can we produce
reproducible CIS EKS evidence without clicking through a console?

### Architecture and controls

```text
supply-chain/       Syft SPDX SBOM -> Trivy image/config CRITICAL gates
                    -> Cosign keyless GitHub OIDC + Rekor verify (trusted refs)
policies/           Kyverno v1.20.0 CEL ValidatingPolicy + ImageValidatingPolicy
                    + 48 unit assertions + restricted mcp-sandboxed namespace
sandboxing/         gVisor release-20261221.0 RuntimeClass (runsc), AL2023
                    containerd 2.x/nodeadm setup, hardened agent pod, IMDS-blocking NetworkPolicy
falco-rules/        Falco chart 9.2.2 / 0.45.2 modern eBPF, leastPrivileged,
                    custom gateway shell/secret/IMDS rules + positive/negative validation
benchmarks/         security namespace, kube-bench v0.17.0 eks-1.8.0 Job,
                    Trivy Operator 0.39.0 (trivy 0.77.0, eks-cis-1.4) + report template
scripts/            validate-k8s.sh + reproducible offline/live red-team harness
```

**Supply chain:** a tiny dependency-free Go demo service is built from pinned
digest bases (Go `1.27.5` builder to `distroless/static-debian12:nonroot`,
UID/GID `65532:65532`). The reusable GitHub Actions workflow builds and scans
on pull requests without pushing or signing; trusted `main`/tag pushes push the
scanned image by commit SHA (never `:latest`), generate an SPDX JSON SBOM with
Syft `v1.58.0` uploaded as an artifact, run Trivy `v0.77.0` image and
config/IaC scans failing on `CRITICAL`, then sign keylessly with Cosign
`v3.1.7` using GitHub OIDC and immediately verify with exact certificate
identity, expected issuer, and Rekor transparency-log threshold `1`. The
`id-token: write` permission exists only on the signing job.

**Admission:** Kyverno `v1.20.0` (chart `3.10.0`) enforces latest-tag,
privileged/host-namespace/hostPort, hostPath, and image-signature rules in
`apps` and `mcp-sandboxed`. Kyverno 1.20 removed legacy `ClusterPolicy`
execution, so the approved version uses native CEL `ValidatingPolicy` and
`ImageValidatingPolicy` objects with keyless GitHub OIDC identities, Rekor
verification (`insecureIgnoreTlog: false`), scoped GHCR image matching,
`mutateDigest: true`, `required: true`, and `verifyDigest: true`. The
`mcp-sandboxed` namespace enforces `restricted` Pod Security Standards.

**Sandboxing and runtime detection:** gVisor `release-20261221.0` is installed
on AL2023 with containerd 2.x `version = 3` nodeadm config and a SHA256-checked
multi-file install (`runsc`, `containerd-shim-runsc-v1`, `gvisor-bin/`). The
sandboxed untrusted MCP agent pod runs with `runtimeClassName: gvisor`, UID/GID
`65532`, read-only root filesystem, dropped capabilities, RuntimeDefault
seccomp, no service-account token, Karpenter workload toleration, and a
default-deny NetworkPolicy that never allowlists IMDS `169.254.169.254`.
Falco `0.45.2` chart `9.2.2` uses `modern_ebpf` with
`leastPrivileged: true`, loader disabled, and `falcoctl` artifact pulls
disabled for the NAT-less VPC; repo-managed rules detect unexpected shell
spawn, sensitive secret file reads, and IMDS connections from the gateway
container. Host-side Falco visibility into gVisor Sentry syscalls is limited;
gVisor pods rely on admission, NetworkPolicy, IMDSv2 hop limits, and the
sandbox boundary (documented in ADR-002).

**Benchmarks and red-team verification:** a dedicated `security` namespace
carries a documented privileged PSA boundary for node-level tooling.
kube-bench `v0.17.0` runs `--benchmark eks-1.8.0` from a digest-pinned image;
Trivy Operator `0.39.0` (Trivy `0.77.0`) produces `eks-cis-1.4` and PSS
compliance reports; a report template captures findings, inherited AWS-managed
controls, remediation owners, and sign-off. `scripts/red-team-verify.sh`
re-proves everything in CI offline: Kyverno `apply` fixtures prove rejection of
unsigned images, privileged pods, `:latest`, and hostPath, plus acceptance of
a signed image and a compliant hardened pod; Kyverno unit tests (`48` policy + `3` sandboxing
assertions) pass; pinned Falco validates the custom rules (`Ok`) and rejects an
invalid fixture. Its `--live` mode uses `kubectl apply --dry-run=server` and
read-only checks against the deployed cluster, leaving zero test objects
behind.

### Verified evidence

- Three charts lint/template and strict kubeconform: Kyverno 79 rendered
  (57 valid, 22 CRD envelopes skipped), Falco 3 valid, Trivy Operator 32
  rendered (20 valid, 12 CRD envelopes skipped), raw manifests 28 resources
  in 12 files valid — 0 invalid/errors.
- `kyverno test policies/tests`: 48 passed; `kyverno test sandboxing/tests`:
  3 passed.
- Trivy config CRITICAL gate: 15 targets, 0 misconfigurations.
- Checkov Kubernetes: 254 passed, 0 failed, 12 skipped (11 documented inline
  exceptions for the node-level kube-bench Job, 1 documented demo image-tag
  skip).
- Red-team harness offline: 10 checks passed, 0 failed in CI.
- Post-merge `main` supply-chain run performed live GHCR push, SBOM upload,
  Trivy scans, keyless Cosign signing, and Rekor verification successfully.

### Links

- Repository: <https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening>
- [ADR-001 supply chain and admission](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/main/docs/adr/ADR-001-supply-chain-and-admission-policies.md)
- [ADR-002 runtime security and benchmarks](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/main/docs/adr/ADR-002-runtime-security-sandboxing-and-benchmarks.md)
- [ADR-003 red-team and portfolio synthesis](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/main/docs/adr/ADR-003-red-team-verification-and-portfolio-synthesis.md)

### Cross-project narrative

The four repositories form one defense-in-depth story: Project 1 establishes
the zero-trust AWS account and network; Project 2 builds a policy-driven
OAuth/MCP security gateway; Project 3 deploys and observes that gateway on an
EKS platform with GitOps, Cilium, Karpenter, and strict CI validation; Project
4 proves the artifacts and workloads running there are signed, admitted,
sandboxed, monitored, benchmarked, and repeatably tested. Each project keeps
its own scope, but the interfaces align: Project 1 outputs feed Project 3
Terraform; Project 2's image and runtime contract are deployed by Project 3's
chart; and Project 4 targets Project 3's namespaces, gateway labels/ports,
EKS 1.36/AL2023 platform, and NAT-less ECR endpoint model.

---

## GitHub Profile (`github.com/kpdagrt22`) Pinning and Presentation Checklist

### Recommended pinning order (4 pinned repositories)

| Order | Repository | One-line description (verified/current or refine) | Topics | Verification / presentation links |
| --- | --- | --- | --- | --- |
| 1 | **k8s-runtime-supplychain-hardening** | CKS-aligned Kubernetes supply-chain, admission, sandboxing, and runtime hardening blueprint (Kyverno, Cosign/Rekor, Syft, Trivy, Falco, gVisor). | `cks`, `kubernetes-security`, `kyverno`, `falco`, `cosign`, `syft`, `trivy`, `gvisor`, `supply-chain-security`, `devsecops` | [README](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening#readme), [CI workflow](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/ci.yml), [Supply Chain workflow](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/supply-chain.yml), ADR-001–003 |
| 2 | **eks-gitops-platform-blueprint** | EKS GitOps platform blueprint: Terraform EKS foundation, Cilium, Karpenter, Argo CD, External Secrets, observability, and CKA runbooks. | `argocd`, `cilium`, `cka`, `devsecops`, `eks`, `gitops`, `karpenter`, `kubernetes`, `platform-engineering`, `terraform` | [README](https://github.com/kpdagrt22/eks-gitops-platform-blueprint#readme), [CI workflow](https://github.com/kpdagrt22/eks-gitops-platform-blueprint/actions/workflows/ci.yml), observability guide, runbooks/ADRs |
| 3 | **mcp-oauth21-security-gateway** | Production-grade Go OAuth 2.1 + PKCE Security Gateway for Model Context Protocol (MCP) servers with bound agent identities, tool-level policy, and OpenTelemetry. | `devsecops`, `golang`, `mcp`, `oauth2`, `opentelemetry`, `pkce`, `platform-engineering`, `postgresql`, `security-gateway`, `zero-trust` | [README](https://github.com/kpdagrt22/mcp-oauth21-security-gateway#readme), [CI workflow](https://github.com/kpdagrt22/mcp-oauth21-security-gateway/actions), `deploy/terraform` |
| 4 | **aws-zero-trust-landing-zone-tf** | Modular Zero-Trust AWS Security Landing Zone in Terraform: GitHub Actions OIDC, KMS CMKs, VPC Endpoints, CloudTrail/GuardDuty/Security Hub, and ephemeral cost guardrails. | `aws`, `aws-security`, `cloud-security`, `devsecops`, `github-oidc`, `iac`, `platform-engineering`, `terraform`, `zero-trust` | [README](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf#readme), [CI workflow](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf/actions), modules/ADRs |

Why this order: the CKS supply-chain/runtime hardening capstone leads, followed
by the EKS platform that runs Project 2, the gateway implementation itself, and
the AWS landing zone foundation beneath them.

### Checklist

- [ ] **Pin all four repositories** in the order above on `github.com/kpdagrt22`
      (GitHub profile → Customize your pins), in addition to any existing pinned
      repos; keep at most six pins so all four flagship repos are visible without
      scrolling.
- [ ] **Profile README:** create/maintain `kpdagrt22/kpdagrt22` README with a
      short positioning statement (Cloud/Platform Security, Kubernetes/CKS,
      DevSecOps, Terraform), links to `thisiskp.in`, the four repositories in
      narrative order (1→4), and the `thisiskp.in` case-study links once
      published.
- [ ] **One-line repo descriptions:** align GitHub repository descriptions with
      the table above; keep each focused on outcome and stack; avoid unverified
      claims or metrics.
- [ ] **Topics:** confirm each repo's topics match the table (Project 4 topics
      are already set to the ten listed); add `cks`/`kubernetes-security` to the
      profile topics if GitHub profile topics are used.
- [ ] **Homepage/website field:** once case studies are live on `thisiskp.in`,
      set each repository's website field to its `thisiskp.in` case-study URL
      (currently empty) and add the link to the top of each README.
- [ ] **Verification links:** ensure each README links to its CI workflows,
      ADRs/runbooks, and (for Project 4) the supply-chain workflow plus the
      offline red-team verification command; verify badge URLs resolve on
      GitHub after the final merge.
- [ ] **Social proof/status:** keep CI badges near the top of READMEs, link
      `SECURITY.md`, and make sure no invented numbers or employer references
      appear anywhere in profile/case-study copy.
- [ ] **Final visual pass:** preview the profile in a private browser window,
      check narrow-screen rendering of Mermaid diagrams on GitHub, and verify
      all repository/case-study links return HTTP 200.
