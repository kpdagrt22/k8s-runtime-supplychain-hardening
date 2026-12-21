# k8s-runtime-supplychain-hardening

CKS + Staff/Lead Security blueprint for Kubernetes runtime protection,
software supply-chain verification, admission policy, and sandboxing on Amazon
EKS. This is the fourth project in the portfolio and layers onto the first three:

- [aws-zero-trust-landing-zone-tf](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf) - Project 1: NAT-less VPC, KMS, and security baseline.
- [mcp-oauth21-security-gateway](https://github.com/kpdagrt22/mcp-oauth21-security-gateway) - Project 2: OAuth 2.1 + MCP security gateway.
- [eks-gitops-platform-blueprint](https://github.com/kpdagrt22/eks-gitops-platform-blueprint) - Project 3: EKS 1.36, Cilium, Karpenter, Argo CD, gateway chart, and observability.

## Status

**Phase 0 — repository baseline.** Implementation lands through three reviewed
Mega-PRs:

1. `supply-chain/` (Syft SPDX SBOM, Trivy CRITICAL gates, Cosign keyless
   signing + Rekor verification), `policies/` (Kyverno admission policies +
   `kyverno test`), CI, and ADR-001.
2. `sandboxing/` (gVisor `runsc` on EKS AL2023), `falco-rules/` (modern eBPF
   runtime detection), `benchmarks/` (kube-bench EKS + Trivy Operator), and
   ADR-002.
3. Reproducible red-team verification harness, four-project portfolio
   synthesis, and ADR-003.

## Security

No credentials, private keys, account IDs, or plaintext secrets are committed.
CI is static verification only: it does not run `terraform apply`, deploy to a
cluster, or mutate live infrastructure. See [SECURITY.md](SECURITY.md).

## License

Apache License 2.0. See [LICENSE](LICENSE).
