# Supply Chain

The `supply-chain/` directory contains a minimal, non-root distroless demo
service and the reusable/triggered GitHub Actions supply-chain workflow that
builds, inventories, scans, signs, and verifies it.

## Pipeline (`.github/workflows/supply-chain.yml`)

The workflow runs on `pull_request`, pushes to `main`, `v*` tags,
`workflow_dispatch`, and can be called by other workflows (`workflow_call`).

| Stage | Tool / pin | Behavior |
| --- | --- | --- |
| Build | `docker/build-push-action@c3c9e263c25d99ce0380d002d59b67737d91b0dc` (v7.4.0), `golang:1.27.5-bookworm` and `gcr.io/distroless/static-debian12:nonroot` pinned by digest | Builds `supply-chain/demo-app` (`65532:65532`, `/healthz`, `/readyz`, port `8080`), runs `go test ./...` in the builder, loads image locally |
| SPDX SBOM | `anchore/sbom-action@dfcb83b97731532d72be422cbc51ee64adb6fd56` (v0.24.4), Syft `v1.58.0` | Generates `sbom/demo-app.spdx.json` (SPDX JSON) and uploads it as the `demo-app-spdx-sbom` artifact via `actions/upload-artifact@cf430e030ddbb5b0abf93d22962f4752f3646cd9` (v7.0.2) |
| Image scan | `aquasecurity/trivy-action@ed142fd0673e97e23eac54620cfb913e5ce36c25` (v0.36.0), Trivy `v0.77.0` | Fails (`exit-code: 1`) on any `CRITICAL` vulnerability |
| IaC/config scan | same Trivy action, explicit `version: v0.77.0` | Scans repository IaC/config (`scan-type: config`), fails on any `CRITICAL` misconfiguration |
| Registry push | `docker/login-action@8aa5831fb8d48d8f76594c7ddde61ae58019f550` (v4.8.0), GHCR | Trusted `main`/`v*` pushes only, after scans pass; image tagged with commit SHA (never `:latest`) |
| Sign + verify | `sigstore/cosign-installer@881c63bd87e38389154debd8331404ce7ca8a3ab` (v4.1.4), Cosign `v3.1.7` | Trusted pushes only; `cosign sign --yes` keyless GitHub OIDC signature, followed immediately by strict `cosign verify --certificate-identity ... --certificate-oidc-issuer https://token.actions.githubusercontent.com --rekor-threshold 1` |

**Permissions:** workflow-level `contents: read`; build/scan job adds
`packages: write` for GHCR push; `id-token: write` exists **only** on the
`sign-and-verify` job, which has no build/scan steps. PR builds run build +
Syft + Trivy without pushing or signing.

**Reusable caller example:**

```yaml
jobs:
  supply-chain:
    permissions:
      contents: read
      packages: write
      id-token: write
    uses: kpdagrt22/k8s-runtime-supplychain-hardening/.github/workflows/supply-chain.yml@main
```

## Local helper scripts

Requires `syft` (v1.58.0), `trivy` (v0.77.0), and `cosign` (v3.1.7) on `PATH`:

```bash
# SPDX JSON SBOM
bash supply-chain/scripts/generate-sbom.sh <image-ref> sbom/demo-app.spdx.json

# Fail on CRITICAL image vulnerabilities
bash supply-chain/scripts/scan-image.sh <image-ref>

# Strict keyless verification (Rekor threshold defaults to 1)
bash supply-chain/scripts/verify-signature.sh \
  ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app@sha256:<digest> \
  "https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/.github/workflows/supply-chain.yml@refs/heads/main"

# IaC/config CRITICAL gate
trivy config --exit-code 1 --severity CRITICAL .
```

## Kubernetes reference manifest

`supply-chain/demo-app/kubernetes.yaml` is a hardened Deployment, Service, and
NetworkPolicy for the signed demo image in Project 3's `apps` namespace. It is
validated statically by kubeconform and Checkov and is not applied by CI. The
single Checkov `CKV_K8S_43` skip records that Kyverno `ImageValidatingPolicy`
mutates the signed tag to the verified immutable digest at admission.

## NAT-less EKS note

Project 3's VPC has no NAT Gateway. The workflow publishes the signed demo
image to public GHCR for portfolio CI; to admit it in the NAT-less cluster,
mirror the signed image to ECR through an operator workflow and keep the
Kyverno `ImageValidatingPolicy` image-reference scope/attestor identity aligned
with the registry and signer actually used.
