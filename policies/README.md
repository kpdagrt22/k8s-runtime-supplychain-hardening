# Policies

The policies are in a Helm chart that works in any cluster:
[`charts/workload-policies`](../charts/workload-policies/README.md). This
directory has the settings for the cluster of this project, and the tests.

| File | What it is |
| --- | --- |
| `workload-policies-values.yaml` | The settings for the chart: block in `apps` and `mcp-sandboxed`, allow images from two registries, and check the origin of the gateway image and the signature of our own images |
| `kyverno-values.yaml` | The settings for Kyverno (chart `3.10.0`, Kyverno `v1.20.0`), with notes for a copy of its images in ECR |
| `namespaces/restricted-baseline.yaml` | The namespace `mcp-sandboxed` with the Pod Security Standard `restricted` |
| `tests/` | Pods and Deployments that must be accepted or refused |
| `tests/red-team/` | The same for `scripts/red-team-verify.sh`, one attack for each file |

The namespace `apps` belongs to the
[EKS project](https://github.com/kpdagrt22/eks-gitops-platform-blueprint), which
already sets `restricted` for it.

## Install

```bash
kubectl apply -f benchmarks/security-namespace.yaml
helm repo add kyverno https://kyverno.github.io/kyverno
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 \
  --namespace security --values policies/kyverno-values.yaml --wait
kubectl apply -f policies/namespaces/restricted-baseline.yaml
helm upgrade --install workload-policies charts/workload-policies \
  --namespace security --values policies/workload-policies-values.yaml
```

CI runs these commands on a throwaway cluster and then attacks it.

## Test without a cluster

You need `helm` `3.22.2` and the Kyverno tool `v1.20.0` (SHA256 for Linux:
`06b8f3ca7b5626473be8fb4d343ad54ab84e317142766f72420e7d44b80942e2`, for the
Windows zip: `8f90ecd540b87252eb6d43702bdf2543f7fd026043b4b28de4540338cf247725`).

```bash
bash scripts/test-policies.sh
```

To see what the policies say about your own manifest:

```bash
bash scripts/test-policies.sh --render-only
kyverno apply policies/tests/rendered/policies.yaml \
  --values-file policies/tests/values.yaml --resource my-pod.yaml
```

## Good to know

- The tests look up real images: two of the demo app, one signed and one from
  before signing worked, and version 0.3.0 of the gateway. Do not delete them from
  GHCR.
- The first check of the signature or the origin of an image took 8 to 15 seconds on a home
  connection. The limit is 30 seconds, the most that Kubernetes allows.
- The check asks the registry and `rekor.sigstore.dev`. The EKS project has no
  internet access, so these policies do not work there without a proxy.
- With copies of the images in ECR, add your ECR registry to `allowedRegistries`
  and to the images under `verifyOrigin` and `verifySignatures`. Copy the
  signatures and the build records too.
- The policies use the new Kyverno API (`policies.kyverno.io`), because `v1.20`
  no longer runs the old `ClusterPolicy`. See
  [ADR-001](../docs/adr/ADR-001-supply-chain-and-admission-policies.md).
