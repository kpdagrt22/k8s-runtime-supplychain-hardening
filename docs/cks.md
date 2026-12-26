# CKS topics in this repository

The [Certified Kubernetes Security Specialist](https://training.linuxfoundation.org/certification/certified-kubernetes-security-specialist/)
exam has a list of topics. This table shows where you find a working example.
"Project 3" is the [EKS platform](https://github.com/kpdagrt22/eks-gitops-platform-blueprint),
"Project 4" is this repository, and "Project 1" the [AWS account setup](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf).

| CKS domain | Verified implementation | Evidence / tests |
| --- | --- | --- |
| **Cluster Hardening** | Kyverno `ValidatingPolicy` + `ImageValidatingPolicy`; `restricted` PSA for `apps`/`mcp-sandboxed`; isolated privileged `security` namespace for node-level tools; webhook excludes `kube-system`/`security`; RBAC/AppProject boundaries in Project 3 | `charts/workload-policies`, `policies/namespaces/restricted-baseline.yaml`, `policies/kyverno-values.yaml`, `benchmarks/security-namespace.yaml`, `scripts/test-policies.sh`, red-team fixtures under `policies/tests/red-team/` |
| **Supply Chain Security** | Distroless non-root demo image; a reusable build workflow: signed SPDX SBOM for each platform, Trivy `CRITICAL` gate before the push, SLSA provenance, keyless Cosign signing with GitHub OIDC in a job of its own, strict Rekor verification on trusted `main`/tags; scoped `ImageValidatingPolicy` (GitHub OIDC identity + Rekor + digest mutation) | `supply-chain/demo-app/Dockerfile`, `.github/workflows/build-image.yml`, `.github/workflows/supply-chain.yml`, `charts/workload-policies/templates/policies/verify-signatures.yaml`, `scripts/red-team-verify.sh` unsigned-image fixture, live `main` Supply Chain run (signed digest + Rekor verification) |
| **Runtime Security** | Falco `0.45.2` chart `9.2.2`, modern eBPF driver, `leastPrivileged: true`, loader disabled, `falcoctl` pulls disabled for NAT-less VPC; own rules for a shell in a container, the read of a secret, and a connection to the metadata service `169.254.169.254`; positive + negative `falco --validate` CI checks | `falco-rules/rules.yaml`, `falco-rules/tests/invalid-rule.yaml`, `falco-rules/values.yaml`, `.github/workflows/ci.yml` Falco validation step, `scripts/red-team-verify.sh` Falco rows |
| **Sandboxing** | gVisor `release-20261221.0` `RuntimeClass` (`runsc`); AL2023 containerd 2.x `version = 3` nodeadm inline TOML / `/etc/eks/nodeadm.d/` drop-in + SHA256-verified multi-file installer; hardened untrusted MCP agent pod (`65532:65532`, read-only rootfs, drop ALL, RuntimeDefault seccomp, Karpenter toleration); default-deny NetworkPolicy blocking IMDS | `sandboxing/runtimeclass-gvisor.yaml`, `sandboxing/eks-al2023/*`, `sandboxing/mcp-agent-pod.yaml`, `sandboxing/networkpolicy.yaml`, `sandboxing/tests`, `scripts/validate-k8s.sh` |
| **Compliance & Evidence** | Pinned kube-bench `v0.17.0` EKS Job with `--benchmark eks-1.8.0`; Trivy Operator `0.39.0` (`trivy:0.77.0`) with `eks-cis-1.4`, `k8s-pss-baseline-0.1`, `k8s-pss-restricted-0.1`, `infraAssessmentScannerEnabled: false`; compliance report template with inherited AWS-control handling; reproducible red-team harness offline + live `--dry-run=server`/read-only checks | `benchmarks/kube-bench-eks-job.yaml`, `benchmarks/trivy-operator-values.yaml`, `benchmarks/compliance-report-template.md`, `benchmarks/README.md`, `scripts/red-team-verify.sh`, `.github/workflows/ci.yml` |

Supporting CKS exam domains are covered across the portfolio: cluster
architecture/installation/configuration (Projects 1, 3, 4 nodeadm/gVisor),
workloads and scheduling (Project 3 Karpenter NodePools, PDB/HPA, tolerations;
Project 4 sandboxed pod), services and networking (Project 3 Cilium/NetworkPolicy,
Project 4 IMDS-blocking NetworkPolicy), storage (hostPath denial, read-only
rootfs, Project 3 emptyDir/RDS backup runbook), and troubleshooting (Project 3
CKA runbooks 01-03 plus Project 4 live red-team checks).
