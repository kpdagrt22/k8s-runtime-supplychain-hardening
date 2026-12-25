# Kyverno Policies (`policies/`)

Kyverno `v1.20.0` admission policies, unit tests, restricted Pod Security
baseline, and chart values for the dedicated `security` namespace.

> **Kyverno 1.20 API note:** Kyverno v1.20 removed execution and write
> acceptance for legacy `kyverno.io/v1` `ClusterPolicy`/`Policy` objects. These
> policies use the native CEL APIs served by chart `3.10.0`/Kyverno `v1.20.0`:
> `policies.kyverno.io/v1beta1` `ValidatingPolicy` and
> `ImageValidatingPolicy`. See [ADR-001](../docs/adr/ADR-001-supply-chain-and-admission-policies.md).

## Files

| File | Kind / purpose |
| --- | --- |
| `cluster/01-disallow-latest-tag.yaml` | `ValidatingPolicy` `disallow-latest-tag`: rejects `:latest`/untagged images in `apps` and `mcp-sandboxed`, requires a non-latest tag or `@sha256` digest for containers, initContainers, ephemeralContainers |
| `cluster/02-disallow-privileged.yaml` | `ValidatingPolicy` `disallow-privileged`: blocks `privileged: true`, `hostPID`, `hostIPC`, `hostNetwork`, and `hostPort` |
| `cluster/03-disallow-hostpath.yaml` | `ValidatingPolicy` `disallow-hostpath`: blocks `hostPath` volumes |
| `cluster/04-verify-image-signatures.yaml` | `ImageValidatingPolicy` `verify-image-signatures`: keyless Cosign signature verification for `ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening*`, GitHub OIDC identity pinning, Rekor transparency log (`insecureIgnoreTlog: false`), `mutateDigest: true`, `required: true`, `verifyDigest: true` |
| `namespaces/restricted-baseline.yaml` | `Namespace` `mcp-sandboxed` with `pod-security.kubernetes.io/enforce/audit/warn: restricted` (`latest`) |
| `tests/kyverno-test.yaml`, `tests/resources/pods.yaml` | `kyverno test` manifest + 12 pod fixtures covering pass/fail cases for every policy |
| `kyverno-values.yaml` | Helm values for Kyverno chart `3.10.0` (`v1.20.0`) with ECR mirror override guidance and `kube-system`/`security` webhook exclusions |

Project 3's `apps` namespace already enforces `restricted`; these policies do
not modify Project 3 namespaces or manifests.

## Test and validate

Pinned Kyverno CLI `v1.20.0` (Linux x86_64 SHA256
`06b8f3ca7b5626473be8fb4d343ad54ab84e317142766f72420e7d44b80942e2`,
Windows zip SHA256 `8f90ecd540b87252eb6d43702bdf2543f7fd026043b4b28de4540338cf247725`):

```bash
kyverno version
kyverno test policies/tests

# Static Helm render + strict kubeconform (requires helm 3.22.2 and
# KUBECONFORM_BIN or docker for ghcr.io/yannh/kubeconform:v0.8.0)
bash scripts/validate-k8s.sh
```

Current test result: **48 tests passed, 0 failed** (`kyverno v1.20.0`).

Offline red-team fixtures can be run directly with `kyverno apply`, for
example:

```bash
kyverno apply policies/cluster/ \
  --resource policies/tests/resources/pods.yaml \
  --output-format table
```

## Scope and exclusions

- Policies apply only to Pods created/updated in namespaces `apps` and
  `mcp-sandboxed` (`matchConditions`), so `kube-system`, `security`,
  `observability`, and other namespaces are not blocked. They also check debug
  containers added to a running pod (`kubectl debug`), which is why each policy
  lists `pods/ephemeralcontainers` next to `pods`.
- `04-verify-image-signatures.yaml` only verifies images matching
  `ghcr.io/kpdagrt22/k8s-runtime-supplychain-hardening*`; images from other
  registries are skipped by `matchImageReferences` (covered by positive scope
  fixtures in `kyverno test`).
- Trusted signer identities are exact for
  `supply-chain.yml@refs/heads/main` and regexp-scoped to `vX.Y.Z*` tags from
  the same workflow. Rekor verification is mandatory (`insecureIgnoreTlog:
  false`). Each identity has its own attestor, because Kyverno `v1.20.0`
  refuses every image if one attestor lists several identities.
- The signature check has a limit of 30 seconds, the highest value Kubernetes
  allows. It took 8 to 15 seconds in a test cluster on a home connection; the
  default limit is 10 seconds.
- The signature tests look up two real images of the demo app, one signed and
  one from before signing worked. Do not delete them from GHCR.
- Keyless verification looks up the image in its registry and Rekor; the
  NAT-less Project 3 VPC needs registry/Rekor reachability or an operator
  overlay aligned to an ECR mirror.

## ECR mirror (NAT-less EKS lab)

Mirror the five images listed in `kyverno-values.yaml` comments to ECR at tag
`v1.20.0`, then uncomment/set the `admissionController`, `backgroundController`,
`cleanupController`, and `reportsController` image registry/repository/tag
overrides. Keep the `config.webhooks.namespaceSelector` exclusions for
`kube-system` and `security`.

## Install (operator procedure, not run in CI)

```bash
helm upgrade --install kyverno kyverno/kyverno \
  --version 3.10.0 \
  --namespace security --create-namespace \
  --values policies/kyverno-values.yaml
kubectl apply -f policies/namespaces/restricted-baseline.yaml
kubectl apply -f policies/cluster/
```

CI never deploys these resources; Mega-PR #3's red-team harness will add
live-cluster checks.
