# ADR-001: Supply-Chain Pipeline and Kyverno Admission Policies

- **Status:** Accepted
- **Date:** 2026-12-21
- **Scope:** Mega-PR #1 (`feat/supply-chain-and-kyverno-policies`)
- **Related:** Project 1 landing zone, Project 2 gateway, Project 3 EKS GitOps platform

## Context

Project 4 (`k8s-runtime-supplychain-hardening`) adds the CKS/Staff security
layer on top of the three-project platform. Mega-PR #1 must deliver:

- A reproducible container supply-chain pipeline: build a minimal non-root
  distroless demo image, generate an SPDX JSON SBOM with Syft, fail on CRITICAL
  vulnerabilities/misconfigurations with Trivy, sign keylessly with Cosign +
  GitHub OIDC, and immediately verify the signature and Rekor transparency log
  entry.
- Admission policies blocking unsigned images, `:latest`/untagged images,
  privileged/host-namespace/hostPort pods, and `hostPath` volumes, with
  automated unit tests and a restricted Pod Security Standards namespace
  baseline.
- Static CI (Gitleaks, yamllint, shell syntax, Helm lint/template, kubeconform
  strict with pinned Datree CRD catalog, `kyverno test`, Trivy config CRITICAL
  scan, Checkov Kubernetes, actionlint) with no cluster or AWS mutation.

Projects 1-3 established the guardrails: no plaintext secrets in Git,
SHA-pinned GitHub Actions, verified tool/chart versions, repo-local noreply Git
identity, and static-only CI.

## Decisions

### 1. Kyverno v1.20.0 (chart 3.10.0) over OPA Gatekeeper

Kyverno is selected because it provides:

- Native Kubernetes admission policy objects and a built-in image verification
  path with keyless Cosign, Fulcio OIDC identity, and Rekor transparency log
  settings (no external `Ratify`/`cosigned` controller or custom Rego HTTP
  verification required).
- A first-class CLI (`kyverno test`, `kyverno apply`) for offline unit and
  red-team testing in CI (`v1.20.0`, Linux asset SHA256
  `06b8f3ca7b5626473be8fb4d343ad54ab84e317142766f72420e7d44b80942e2`).
- A simpler review surface for platform teams than Gatekeeper's split between
  Rego `ConstraintTemplate` and `Constraint` objects. OPA Gatekeeper remains a
  valid option for organizations already standardized on Rego; it is not
  required here.

**Verified Kyverno 1.20 API change:** Kyverno `v1.20.0` removed execution and
write acceptance for legacy `kyverno.io/v1` `ClusterPolicy`/`Policy` objects
(the API remains read/list/export/delete only). To keep the approved
`v1.20.0`/chart `3.10.0` pin, the policies use the native CEL types served by
the chart CRDs:

- `policies.kyverno.io/v1beta1` `ValidatingPolicy` for `disallow-latest-tag`,
  `disallow-privileged`, and `disallow-hostpath`.
- `policies.kyverno.io/v1beta1` `ImageValidatingPolicy` for keyless image
  signature verification (replacing legacy `verifyImages`, with `keyless`
  identities, Cosign `ctlog` Rekor URL, `matchImageReferences`, and
  `validationConfigurations`: `mutateDigest: true`, `required: true`,
  `verifyDigest: true`).

This preserves the functional controls and keeps `kyverno test` executable
with the approved Kyverno version. If Architect prefers the legacy object
shapes, the alternative is downgrading Kyverno to the last release supporting
legacy execution; that would change the approved version pin.

### 2. Keyless Cosign/Rekor trust boundary and supply-chain workflow

`.github/workflows/supply-chain.yml` is both triggered (PRs, `main`, `v*` tags,
manual) and reusable (`workflow_call`):

- **Pinned actions (40-char SHAs):** `actions/checkout@3d3c42e5...` (v7.0.1),
  `docker/setup-buildx-action@f87e5991...` (v4.4.1),
  `docker/build-push-action@c3c9e263...` (v7.4.0),
  `anchore/sbom-action@dfcb83b9...` (v0.24.4),
  `actions/upload-artifact@cf430e03...` (v7.0.2),
  `aquasecurity/trivy-action@ed142fd0...` (v0.36.0),
  `docker/login-action@8aa5831f...` (v4.8.0),
  `sigstore/cosign-installer@881c63bd...` (v4.1.4).
- **Explicit tool pins:** Syft `v1.58.0` (`syft-version`), Trivy `v0.77.0`
  (`version`, overriding the action default `v0.70.0`), Cosign `v3.1.7`
  (`cosign-release`, overriding the action default `v3.1.5`).
- **Least privilege:** workflow-level `contents: read`. The
  `build-and-scan` job has `contents: read` + `packages: write` (only needed
  to push the scanned image on trusted refs). The `sign-and-verify` job is the
  only job with `id-token: write`, has no build/scan steps, and runs only on
  trusted `main`/`v*` refs after scans pass. PR builds and untrusted refs run
  build + Syft + Trivy without pushing or signing.
- **Image:** `supply-chain/demo-app/` is a dependency-free Go 1.27 service
  running as `65532:65532` from digest-pinned
  `gcr.io/distroless/static-debian12:nonroot`, exposing `8080` with `/healthz`
  and `/readyz`. The builder `golang:1.27.5-bookworm` is also digest-pinned and
  runs `go test ./...` during image build. The workflow builds locally with
  `load: true`, scans the local image, and only pushes to
  `ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening/demo-app:<commit-sha>`
  after the CRITICAL gates pass.
- **SBOM:** Syft produces `sbom/demo-app.spdx.json` (SPDX JSON), uploaded as
  the `demo-app-spdx-sbom` artifact.
- **Trivy CRITICAL gate:** both `scan-type: image` and `scan-type: config`
  (`scan-ref: .`) run with `severity: CRITICAL`, `exit-code: 1`,
  `ignore-unfixed: false`, pinned `version: v0.77.0`. Any CRITICAL finding
  blocks the workflow.
- **Signing and transparency log:** trusted pushes run `cosign sign --yes
  <image@digest>` using GitHub OIDC (no long-lived signing key), followed
  immediately by `cosign verify --certificate-identity <exact workflow
  identity> --certificate-oidc-issuer https://token.actions.githubusercontent.com
  --rekor-threshold 1 <image@digest>`. The `sign-and-verify` job logs in to
  GHCR with `GITHUB_TOKEN` (`docker/login-action` pinned `8aa5831f...`) before
  signing because Cosign uses the Docker credential store to push the
  signature OCI layer; jobs run on separate runners, so the build job's login
  does not carry over. Identity is exact (not regexp): `refs/heads/main`
  for `main`, or `refs/tags/<tag>` for tags. Rekor transparency log verification
  is not ignored.
- **Reference manifest:** `supply-chain/demo-app/kubernetes.yaml` is a hardened
  Deployment/Service/NetworkPolicy in `apps` for static scanning. Checkov
  `CKV_K8S_43` is skipped inline with rationale: Kyverno mutates the signed tag
  to the verified digest at admission; no fake digest is committed.

### 3. Policy scope and restricted Pod Security baseline

Application and sandbox namespaces are scoped in `matchConditions`
(`object.metadata.?namespace.orValue("") in ["apps", "mcp-sandboxed"]`), so
system/control-plane namespaces are not blocked by these admission rules.
`policies/namespaces/restricted-baseline.yaml` adds a dedicated
`mcp-sandboxed` namespace with `pod-security.kubernetes.io/enforce/audit/warn:
restricted` (`enforce-version: latest`). Project 3's `apps` namespace already
enforces `restricted`; `platform`/`observability` are untouched.

- `01-disallow-latest-tag.yaml` rejects `:latest` and untagged images; requires
  a valid non-latest tag or `@sha256:<64 hex>` digest across containers,
  initContainers, and ephemeralContainers.
- `02-disallow-privileged.yaml` rejects `privileged: true`, `hostPID`,
  `hostIPC`, `hostNetwork`, and non-zero `hostPort`.
- `03-disallow-hostpath.yaml` rejects any `hostPath` volume.
- `04-verify-image-signatures.yaml` scopes verification to
  `ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening*`, trusts only the
  Project 4 supply-chain workflow identity (main branch exact, semver tags
  regexp) via GitHub OIDC, verifies Cosign signatures against
  `https://rekor.sigstore.dev` with `insecureIgnoreTlog: false`, and sets
  `mutateDigest: true`, `required: true`, `verifyDigest: true`.

**Tests (`kyverno test policies/tests`):** 48 assertions pass against 4 CEL
policies and 12 fixtures, covering positive/negative cases for every policy.
For `ImageValidatingPolicy`, out-of-scope images are confirmed to bypass image
verification (positive scope control), a signed in-scope image is accepted, and
in-scope unsigned images are rejected. Both in-scope images are real builds in
GHCR, pinned by digest.

**Correction, 25 Dec 2026:** the first version of the signature policy refused
every in-scope image, signed or not. It listed two identities in one attestor,
which Kyverno `v1.20.0` does not support. The tests did not show it, because
there was no signed image among the fixtures and the "unsigned" one used a tag
that did not exist. The policies also did not check debug containers. Both are
fixed and tested against a real cluster.

**Change, 26 Dec 2026:** the policies are now in a Helm chart,
[`charts/workload-policies`](../../charts/workload-policies/README.md), instead of
the four files named above. The reasons:

- The namespaces and this repository were written into each file, so nobody else
  could use them.
- The namespaces are now a `namespaceSelector`. The condition above does not work
  for Deployments: Kyverno copies the rules for them and replaces
  `object.metadata.?namespace` with the namespace of the pod template, which is
  empty. So a Deployment with `:latest` was accepted, and only its pods were
  refused. ([kyverno#17767](https://github.com/kyverno/kyverno/issues/17767))
- An update that does not change the pods is no longer checked. Otherwise, a
  workload that is older than the policies could not even get a new label, and an
  old pod with a finalizer could not be deleted.
- The signature policy leaves Deployments alone. It writes the digest into what it
  checks, and Argo CD would see a difference to Git that never goes away.

**Change, 26 Dec 2026, images from elsewhere:** the signature policy only looks at
images whose name is on its list. That left three ways around it, each tried on a
real cluster: a copy of the image in another registry, another way to write the same
name (`docker.io/acme/app` and `acme/app`), and an image mounted as a volume, which
no policy looked at. Now:

- `allowed-registries` refuses images from registries that are not on a list.
- Both policies compare the name after Kyverno has split it, and no longer the
  text. Entries are a registry or a path in it, without wildcards. `ghcr.io/acme*`
  would also match `ghcr.io/acme-fake`.
- All policies that check images also check those in volumes.

**Change, 26 Dec 2026, pods from before the policies:**

- `kubectl debug` was refused for them, even with an allowed image. The policies
  looked at the whole pod again, although a debug container cannot change the rest
  of it. Now they look at the new debug container only.
- `verifyDigest` is off, and the chart checks digests itself. Kyverno checks them
  before the signature and also in its background scan. So in the reports of a
  policy that blocks, every pod with a tag from before looked like one without a
  signature.

### 4. NAT-less EKS mirror guidance

Project 3's VPC has no NAT Gateway; the cluster can pull from ECR via interface
endpoints, not from `reg.kyverno.io` directly. `policies/kyverno-values.yaml`
documents the five Kyverno images to mirror to ECR and the exact per-component
`registry`/`repository`/`tag` overrides. Kyverno's admission webhook excludes
`kube-system` and `security` namespaces to avoid self-deadlock and protect
node-level security tooling planned for Mega-PR #2. The `ImageValidatingPolicy`
scope can be aligned to an ECR repository mirror by an operator overlay when
deploying in the NAT-less lab.

### 5. CI validation

`.github/workflows/ci.yml` (required check `ci`) runs:

- Gitleaks (pinned action `e0c47f4f...`, v3.0.0), yamllint `1.38.0`, `bash -n`
  on all scripts.
- `scripts/validate-k8s.sh`: Helm `3.22.2` pulls Kyverno chart `3.10.0`, lints
  and templates with `policies/kyverno-values.yaml` (79 resources), validates
  rendered chart (57 valid, 22 CRD envelopes skipped) and raw manifests with
  kubeconform `v0.8.0` `-strict` at Kubernetes `1.36.0` using pinned Datree
  catalog commit `6e41066928e40c53fca051e347546547ec96bb43`
  (`policies.kyverno.io/validatingpolicy_v1beta1.json`,
  `imagevalidatingpolicy_v1beta1.json`, `kyverno.io` schemas verified present).
- Kyverno CLI `v1.20.0` installed after SHA256 verification, running
  `kyverno test policies/tests`.
- Trivy `v0.77.0` installed after SHA256 verification, running
  `trivy config --exit-code 1 --severity CRITICAL .`.
- Checkov `3.4.15` Kubernetes scan (`skip_path` excludes
  `policies/tests` fixtures, which are intentionally insecure policy test
  inputs) covering the hardened demo manifest with 0 failures and one
  documented `CKV_K8S_43` skip.
- actionlint `1.7.12` pinned Docker image.

No `terraform apply`, cluster deployment, registry push, or signing occurs in
the `ci` job.

## Consequences

**Positive:** reproducible keyless supply-chain flow with strict identity and
Rekor verification; admission policies enforced with native Kyverno 1.20 CEL
APIs; policy unit tests and red-team-ready policy objects; deterministic
static validation with verified versions; no plaintext secrets or signing keys.

**Tradeoffs / follow-ups:**

- Legacy `kyverno.io/v1` ClusterPolicy/Policy manifests are intentionally not
  used because Kyverno 1.20 refuses them; reviewers expecting `verifyImages`
  should read this ADR and the `ImageValidatingPolicy` equivalent.
- Keyless verification in `ImageValidatingPolicy` contacts the registry/Rekor
  at admission; in the NAT-less VPC, mirror images/signatures and plan for
  Rekor/registry network reachability or an operator-managed verification
  proxy. This is recorded for Mega-PR #2/#3 live checks.
- Positive signed-image admission test waits for the first trusted `main`
  build; red-team harness in Mega-PR #3 will add live admission checks.
- GHCR packages must remain readable by the cluster or be mirrored to ECR for
  the NAT-less lab.
- Dependabot/security settings and branch protection on `main` require the
  `ci` check (strict) and block force pushes/deletions.
