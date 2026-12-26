# EKS Runtime Security and Compliance Report Template

- **Cluster:** `<cluster-name>` (`eks-gitops-dev`)
- **Kubernetes / platform baseline:** EKS `1.36` (Terraform `eks` module `21.30.2`; Cilium `1.20.6`; Karpenter `1.15.5`)
- **Assessment date (UTC):** `<YYYY-MM-DD>`
- **Assessor:** `<name/role>`
- **Git commit assessed:** `<Project 4 commit SHA>` / `<Project 3 commit SHA>`
- **Tool versions:** kube-bench `v0.17.0` (image digest `sha256:6ec44f70a156bc2b622a421c6848b280bfd514fd28ae198d8e78ea1c943984ea`), Trivy Operator chart `0.39.0` (Trivy `0.77.0`), Kyverno `v1.20.0` (chart `3.10.0`), Falco `0.45.2` (chart `9.2.2`), gVisor `release-20261221.0`

> Do not include kubeconfigs, Secret values, tokens, database URLs, account IDs, or personal data in this report. Attach raw JSON reports only after the same redaction review.

## 1. Executive Summary

| Area | Result | Open critical/high | Notes |
| --- | --- | --- | --- |
| CIS Amazon EKS Benchmark `eks-1.8.0` (kube-bench) | `<PASS/FAIL/INHERITED counts>` | `<n>` | Node-level and managed-service checks; EKS-managed control plane items documented as inherited |
| Trivy Operator `eks-cis-1.4` `ClusterComplianceReport` | `<pass/fail>` | `<n>` | `kubectl -n security get clustercompliancereport eks-cis-1.4 -o yaml` |
| Trivy vulnerabilities (`CRITICAL,HIGH`) | `<count>` | `<n>` | `VulnerabilityReport` resources across scanned namespaces |
| Trivy config audit / RBAC / exposed secrets | `<counts>` | `<n>` | `ConfigAuditReport`, `RbacAssessmentReport`, `ExposedSecretReport` |
| Kyverno policy compliance | `<pass/fail>` | `<n>` | `PolicyReport`/`ClusterPolicyReport` for latest-tag, privileged, hostPath, signed images |
| Falco runtime findings | `<count>` | `<n>` | Custom rules: shell spawn, secret file read, IMDS connection |
| Overall risk rating | `<Low/Medium/High/Critical>` | | Sign-off: `<name/date>` |

## 2. Scope and Environment

- Clusters/namespaces in scope: `apps`, `mcp-sandboxed`, `security`; Project 3 `platform`/`observability` reviewed for context.
- Out of scope / inherited AWS-managed EKS controls: managed control plane (kube-apiserver, etcd, kube-controller-manager, kube-scheduler) patching/backup/host access; RDS engine patching; physical security. Record these as **Inherited / Not Applicable** rather than manual failures.
- Node architecture: EKS AL2023, Karpenter workload NodePools (`dedicated=workloads:NoSchedule`), optional gVisor node pool/RuntimeClass `gvisor` (`runsc`).
- PSA boundaries: `apps` and `mcp-sandboxed` enforce `restricted`; `security` enforces `privileged` solely for node-level security tooling.
- Data handling: no secrets or credentials in evidence; redact Secret payloads and kubeconfigs.

## 3. CIS Amazon EKS Benchmark (`eks-1.8.0`, kube-bench `v0.17.0`)

Run command (operator):

```bash
kubectl apply -f benchmarks/security-namespace.yaml
kubectl delete job -n security kube-bench-eks --ignore-not-found
kubectl apply -f benchmarks/kube-bench-eks-job.yaml
kubectl -n security wait --for=condition=complete job/kube-bench-eks --timeout=10m
kubectl -n security logs job/kube-bench-eks
```

| Benchmark section | Pass | Fail | Warn/Info | Inherited/NotScored | Notes |
| --- | --- | --- | --- | --- | --- |
| `node` | `<n>` | `<n>` | `<n>` | `<n>` | kubelet config, file permissions, AL2023 hardening |
| `policies` | `<n>` | `<n>` | `<n>` | `<n>` | Pod Security, RBAC, Secrets, NetworkPolicy |
| `managedservices` | `<n>` | `<n>` | `<n>` | `<n>` | EKS-managed services configuration |
| `controlplane` | `<n>` | `<n>` | `<n>` | `<n>` | Managed by AWS; record inherits/NotScored |

**Findings and remediation**

| ID | Check | Status | Evidence / observation | Remediation owner | Target date | Status |
| --- | --- | --- | --- | --- | --- | --- |
| EKS-01 | `<id>` | `<Fail/Inherited>` | `<redacted summary>` | `<owner>` | `<date>` | `<open/closed>` |

## 4. Trivy Operator Reports (`trivy-operator 0.39.0`)

Run/collect (operator):

```bash
kubectl -n security get clustercompliancereport
kubectl -n security get clustercompliancereport eks-cis-1.4 -o yaml
kubectl -n security get vulnerabilityreports,configauditreports,rbacassessmentreports,exposedsecretreports,sbomreports -A
```

| Report type | Resources scanned | CRITICAL | HIGH | MEDIUM | Notes |
| --- | --- | --- | --- | --- | --- |
| `ClusterComplianceReport` `eks-cis-1.4` | `<n>` | `<n>` | `<n>` | `<n>` | Summary compliance controls |
| `VulnerabilityReport` (images) | `<n>` | `<n>` | `<n>` | `<n>` | CRITICAL gate enforced in supply-chain CI; runtime scan adds drift visibility |
| `ConfigAuditReport` / `ClusterConfigAuditReport` | `<n>` | `<n>` | `<n>` | `<n>` | Workload hardening baseline |
| `RbacAssessmentReport` / `ClusterRbacAssessmentReport` | `<n>` | `<n>` | `<n>` | `<n>` | Least-privilege review |
| `ExposedSecretReport` | `<n>` | `<n>` | `<n>` | `<n>` | Any finding is treated as a credential exposure incident |
| `SbomReport` | `<n>` | — | — | — | Inventory for gateway/demo/agent images |

## 5. Admission Policy Compliance (Kyverno `v1.20.0`)

Policies in `charts/workload-policies`: `disallow-latest-tag`, `disallow-privileged`, `disallow-hostpath`, `verify-signatures-demo-app` (keyless Cosign + Rekor). Namespace baseline: `mcp-sandboxed` restricted PSA.

| Policy | Evaluated resources | Pass | Fail | Exceptions | Notes |
| --- | --- | --- | --- | --- | --- |
| `disallow-latest-tag` | `<n>` | `<n>` | `<n>` | `<none>` | Scoped to `apps` + `mcp-sandboxed` |
| `disallow-privileged` | `<n>` | `<n>` | `<n>` | `<none>` | `privileged`, host namespaces, hostPort |
| `disallow-hostpath` | `<n>` | `<n>` | `<n>` | `<none>` | |
| `verify-signatures-demo-app` | `<n>` | `<n>` | `<n>` | `<none>` | GitHub OIDC identity + Rekor threshold verified for `ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening*` |

Include signed image digest(s) verified (for example the live `main` supply-chain build) and note any NAT-less ECR mirror policy overlay.

## 6. Runtime Detection (Falco `0.45.2`, modern eBPF) and gVisor

- Falco DaemonSet status: `<desired/ready>` in namespace `security`; `driver.kind: modern_ebpf`, `leastPrivileged: true`, `falcoctl` artifact pulls disabled in NAT-less lab; custom rules from `falco-rules/mcp-runtime-rules.yaml` validated in CI.
- gVisor RuntimeClass `gvisor`/handler `runsc`: `<node count>` nodes with `runsc` + `containerd-shim-runsc-v1` + `gvisor-bin/`; sandboxed MCP agent pod running (`dmesg | grep -i gvisor` evidence).

| Rule | Alert count | Notable findings | Notes |
| --- | --- | --- | --- |
| Unexpected Shell Spawned in Gateway Container | `<n>` | `<summary>` | Gateway is distroless; any shell is suspicious |
| Sensitive Secret File Read by Gateway Container | `<n>` | `<summary>` | Gateway secrets are env vars via ESO |
| Outbound Connection to IMDS (`169.254.169.254`) | `<n>` | `<summary>` | Pod Identity + IMDSv2 hop limit 1; NetworkPolicy also blocks IMDS in `mcp-sandboxed` |

**Visibility limitation:** host-side Falco modern-eBPF observes host syscalls for regular containers; gVisor `runsc` handles container syscalls inside its user-space Sentry, so gVisor pods rely primarily on admission policy, NetworkPolicy, IMDSv2 hop limits, and gVisor isolation for runtime protection. Compare with EKS 1.36 Nitro Sandbox (`isolated-sandbox`/`confidential-sandbox`) as an optional stronger isolation tier.

## 7. Remediation Plan and Sign-off

| Priority | Finding | Risk | Owner | Due date | Verification |
| --- | --- | --- | --- | --- | --- |
| P1 | `<finding>` | `<Critical/High>` | `<owner>` | `<date>` | `<test/report>` |
| P2 | `<finding>` | `<Medium>` | `<owner>` | `<date>` | `<test/report>` |

- [ ] All CRITICAL findings remediated or accepted with expiry and rationale.
- [ ] Exceptions documented in Git with expiry and owner.
- [ ] Evidence stored with sensitive fields redacted.
- [ ] Report reviewed and signed: `<name>` / `<date>`.
