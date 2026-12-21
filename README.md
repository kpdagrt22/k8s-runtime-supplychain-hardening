# k8s-runtime-supplychain-hardening

CKS + Staff/Lead Security blueprint for Kubernetes runtime protection,
software supply-chain verification, admission policy, and sandboxing on Amazon
EKS. This is the fourth project in the portfolio and layers onto the first three:

- [aws-zero-trust-landing-zone-tf](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf) - Project 1: NAT-less VPC, KMS, and security baseline.
- [mcp-oauth21-security-gateway](https://github.com/kpdagrt22/mcp-oauth21-security-gateway) - Project 2: OAuth 2.1 + MCP security gateway.
- [eks-gitops-platform-blueprint](https://github.com/kpdagrt22/eks-gitops-platform-blueprint) - Project 3: EKS 1.36, Cilium, Karpenter, Argo CD, gateway chart, and observability.

## Status

- **Phase 0 — repository baseline** (`README.md`, `LICENSE`, `SECURITY.md`,
  `CODEOWNERS`, `.editorconfig`, `.gitignore`, `.yamllint.yml`; public repo,
  security settings, and branch protection on `main`).
- **Mega-PR #1 — supply chain and Kyverno policies** (implemented on
  `feat/supply-chain-and-kyverno-policies`): `supply-chain/` demo app +
  reusable GitHub Actions keyless SBOM/scan/sign pipeline, `policies/` Kyverno
  `v1.20.0` admission policies and tests, restricted namespace baseline, CI,
  and [ADR-001](docs/adr/ADR-001-supply-chain-and-admission-policies.md).
- **Mega-PR #2 — runtime sandboxing and detection** (next): `sandboxing/`
  gVisor `runsc` on EKS AL2023, `falco-rules/` modern eBPF rules, and
  `benchmarks/` kube-bench EKS + Trivy Operator, ADR-002.
- **Mega-PR #3 — red-team verification and portfolio synthesis** (later):
  reproducible red-team script, full four-project README/CKS map, ADR-003.

## Mega-PR #1 Quick Reference

| Area | Location |
| --- | --- |
| Demo image + reference hardened Deployment/Service/NetworkPolicy | `supply-chain/demo-app/` |
| Supply-chain GitHub Actions workflow (Syft SPDX SBOM, Trivy CRITICAL gates, Cosign keyless sign + Rekor verify) | `.github/workflows/supply-chain.yml` |
| Kyverno `v1.20.0` policies (CEL `ValidatingPolicy` / `ImageValidatingPolicy`), tests, namespace baseline, values | `policies/` |
| Static CI (Gitleaks, yamllint, Helm/kubeconform, `kyverno test`, Trivy config, Checkov, actionlint) | `.github/workflows/ci.yml` |
| Helm/kubeconform validation script | `scripts/validate-k8s.sh` |
| Architecture decision record | `docs/adr/ADR-001-supply-chain-and-admission-policies.md` |

> **Kyverno 1.20 API note:** Kyverno `v1.20.0` removed execution and write
> acceptance for legacy `kyverno.io/v1` `ClusterPolicy`/`Policy` objects. The
> approved Kyverno `v1.20.0` / chart `3.10.0` pin is retained and policies use
> the native CEL APIs (`policies.kyverno.io/v1beta1` `ValidatingPolicy` and
> `ImageValidatingPolicy`). See ADR-001 for details.

### Local validation

```bash
# SPDX JSON SBOM, image CRITICAL scan, and IaC/config CRITICAL scan
syft <image-ref> -o spdx-json=sbom/demo-app.spdx.json
trivy image --exit-code 1 --severity CRITICAL <image-ref>
trivy config --exit-code 1 --severity CRITICAL .

# Kyverno policy unit tests (CLI v1.20.0)
kyverno test policies/tests

# Helm lint/template + strict kubeconform with pinned Datree CRD catalog
bash scripts/validate-k8s.sh
```

CI is static verification only: no `terraform apply`, cluster deployment,
registry push, or signing happens in the `ci` workflow. The `supply-chain`
workflow builds/scans on PRs and pushes/signs only on trusted `main`/tag refs.
The reference image is published to
`ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app` (never `:latest`)
and signed keylessly via GitHub OIDC with Rekor verification.

## Security

No credentials, private keys, account IDs, or plaintext secrets are committed.
Container signing uses keyless OIDC; no long-lived signing key exists in this
repository or its secrets. See [SECURITY.md](SECURITY.md).

## License

Apache License 2.0. See [LICENSE](LICENSE).
