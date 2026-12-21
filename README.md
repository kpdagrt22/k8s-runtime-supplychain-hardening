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
- **Mega-PR #1 — supply chain and Kyverno policies** (merged): `supply-chain/`
  demo app + reusable GitHub Actions keyless SBOM/scan/sign pipeline,
  `policies/` Kyverno `v1.20.0` admission policies and tests, restricted
  namespace baseline, CI, and
  [ADR-001](docs/adr/ADR-001-supply-chain-and-admission-policies.md). Live
  `main` supply-chain run signed the demo image with keyless Cosign OIDC and
  verified Rekor transparency-log inclusion.
- **Mega-PR #2 — runtime sandboxing and detection**:
  [ADR-002](docs/adr/ADR-002-runtime-security-sandboxing-and-benchmarks.md).
  - `sandboxing/` — gVisor `release-20261221.0` `RuntimeClass` (`runsc`),
    AL2023 containerd 2.x (`version = 3`, nodeadm drop-in/installer with SHA256
    verification), hardened sandboxed `mcp-agent-pod.yaml`, default-deny
    `NetworkPolicy` blocking IMDS `169.254.169.254`, and `kyverno test`
    verification.
  - `falco-rules/` — Falco chart `9.2.2` (`0.45.2`) modern-eBPF values
    (`leastPrivileged: true`, loader/falcoctl disabled for NAT-less VPC,
    repo-managed rules mounted at `/etc/falco/rules.d/`), custom gateway rules
    (unexpected shell spawn, sensitive secret file read, outbound IMDS
    connection), negative validation fixture, `falco --validate` CI checks.
  - `benchmarks/` — dedicated `security` namespace (documented privileged PSA
    for node-level tooling), pinned kube-bench `v0.17.0` EKS Job
    (`--benchmark eks-1.8.0`), Trivy Operator `0.39.0` values (`trivy:0.77.0`,
    `eks-cis-1.4` + PSS compliance specs, ECR mirror guidance), and compliance
    report template.
- **Mega-PR #3 — red-team verification and portfolio synthesis** (next):
  reproducible red-team script, full four-project README/CKS map, ADR-003.

## Mega-PR #1 / #2 Quick Reference

| Area | Location |
| --- | --- |
| Demo image + reference hardened Deployment/Service/NetworkPolicy | `supply-chain/demo-app/` |
| Supply-chain GitHub Actions workflow (Syft SPDX SBOM, Trivy CRITICAL gates, Cosign keyless sign + Rekor verify) | `.github/workflows/supply-chain.yml` |
| Kyverno `v1.20.0` policies (CEL `ValidatingPolicy` / `ImageValidatingPolicy`), tests, namespace baseline, values | `policies/` |
| gVisor `RuntimeClass`, AL2023 containerd/nodeadm setup, sandboxed MCP agent pod, default-deny/IMDS-blocking NetworkPolicy, Kyverno tests | `sandboxing/` |
| Falco modern-eBPF chart values, custom MCP runtime rules, negative validation fixture | `falco-rules/` |
| `security` namespace, pinned kube-bench EKS Job, Trivy Operator values (`eks-cis-1.4`), compliance report template | `benchmarks/` |
| Static CI (Gitleaks, yamllint, Helm/kubeconform for Kyverno/Falco/Trivy Operator, `kyverno test`, Falco `--validate`, Trivy config, Checkov, actionlint) | `.github/workflows/ci.yml` |
| Helm/kubeconform validation script | `scripts/validate-k8s.sh` |
| Architecture decision records | `docs/adr/ADR-001-*.md`, `docs/adr/ADR-002-*.md` |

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
registry push, or signing happens in the `ci` workflow. `supply-chain` builds
and scans on PRs, and on trusted `main`/tag pushes it pushes, keylessly signs
with GitHub OIDC, and verifies the Rekor transparency log; the current signed
`main` demo digest is
`ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app@sha256:5d84f350a25d57e795980ce48961cf59178cedd9f0110347c3af5cdb8b171cac`.
The reference manifest and Kyverno `ImageValidatingPolicy` use that GHCR scope.

### Runtime security quick commands

```bash
# Kyverno policy tests + sandboxed pod policy verification
kyverno test policies/tests
kyverno test sandboxing/tests

# Falco rules validation (pinned container, Linux/Docker)
docker run --rm -v "$PWD/falco-rules:/rules:ro" \
  falcosecurity/falco:0.45.2@sha256:1562a643953f938e02f47319b5214d93a235f11f646d60e9b8a516fd5a64698e \
  /usr/bin/falco --validate /rules/mcp-runtime-rules.yaml
```

## Security

No credentials, private keys, account IDs, or plaintext secrets are committed.
Container signing uses keyless OIDC; no long-lived signing key exists in this
repository or its secrets. See [SECURITY.md](SECURITY.md).

## License

Apache License 2.0. See [LICENSE](LICENSE).
