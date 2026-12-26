# Install everything on an EKS cluster

These commands install all parts on the cluster of the
[EKS platform](https://github.com/kpdagrt22/eks-gitops-platform-blueprint). CI runs
the same ones on a k3s cluster, except the benchmark job at the end. **They have never run on EKS.**

Run them from the root of this repository. The gVisor sandbox also needs nodes that
were prepared with [this script](../sandboxing/eks-al2023/README.md).

```bash
kubectl apply -f benchmarks/security-namespace.yaml

# Kyverno 3.10.0 / v1.20.0 (values document ECR mirror overrides)
helm repo add kyverno https://kyverno.github.io/kyverno
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 \
  --namespace security --values policies/kyverno-values.yaml --wait
kubectl apply -f policies/namespaces/restricted-baseline.yaml
helm upgrade --install workload-policies charts/workload-policies \
  --namespace security --values policies/workload-policies-values.yaml

# Falco 9.2.2 (create ConfigMap from repo-managed custom rules first)
kubectl -n security create configmap falco-mcp-runtime-rules \
  --from-file=mcp-runtime-rules.yaml=falco-rules/mcp-runtime-rules.yaml \
  --dry-run=client -o yaml | kubectl apply -f -
helm repo add falcosecurity https://falcosecurity.github.io/charts
helm upgrade --install falco falcosecurity/falco --version 9.2.2 \
  --namespace security --values falco-rules/values.yaml

# gVisor RuntimeClass, sandboxed pod, NetworkPolicies (nodes need AL2023 installer)
kubectl apply -f sandboxing/runtimeclass-gvisor.yaml
kubectl apply -f sandboxing/networkpolicy.yaml
kubectl apply -f sandboxing/mcp-agent-pod.yaml

# Benchmarks (see benchmarks/README.md for Trivy Operator Helm install)
kubectl apply -f benchmarks/kube-bench-eks-job.yaml
```

For Trivy Operator, which scans images and settings all the time, see
[benchmarks](../benchmarks/README.md).

Then check that the policies refuse what they should. This starts nothing:

```bash
bash scripts/red-team-verify.sh --live
```

## Without internet access

The network of the EKS platform has no way to the internet, only to ECR, S3 and a
few other AWS services. So copy these into ECR first:

- `reg.kyverno.io/kyverno/*:v1.20.0` (five images)
- `docker.io/falcosecurity/falco:0.45.2`
- `aquasec/kube-bench:v0.17.0`
- `aquasec/trivy:0.77.0`, `trivy-db` and `trivy-java-db`

Copy the gVisor release into S3, or build it into your own node image (AMI).

The settings files have an example for each of them:
[Kyverno](../policies/kyverno-values.yaml), [Falco](../falco-rules/values.yaml),
[Trivy Operator](../benchmarks/trivy-operator-values.yaml) and
[gVisor](../sandboxing/README.md).

Two things do not work without a proxy: the check of signatures, because it asks
`rekor.sigstore.dev`, and the policy for registries as it is set here. Add your ECR
registry to [the settings](../policies/workload-policies-values.yaml).

## What it costs

CI creates nothing in AWS. In your cluster, the parts run on the nodes you already
have: Kyverno with a few small pods, Falco with one pod on each node, and jobs that
end on their own. Copies of images in ECR cost a little for storage. Almost all of
the cost comes from the EKS platform itself.

## Remove it

```bash
kubectl delete job -n security kube-bench-eks --ignore-not-found
kubectl delete -f sandboxing/mcp-agent-pod.yaml --ignore-not-found
kubectl delete -f sandboxing/networkpolicy.yaml --ignore-not-found
kubectl delete -f sandboxing/runtimeclass-gvisor.yaml --ignore-not-found
helm uninstall --namespace security workload-policies
helm uninstall --namespace security trivy-operator
helm uninstall --namespace security falco
helm uninstall --namespace security kyverno
```
