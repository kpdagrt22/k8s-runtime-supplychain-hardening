# Benchmarks and Compliance Evidence (`benchmarks/`)

Cluster-level CIS EKS benchmarking and continuous configuration/vulnerability
reporting for the Project 3 EKS `1.36` platform.

## Files

| File | Purpose |
| --- | --- |
| `security-namespace.yaml` | Dedicated `security` namespace with documented `privileged` PSA rationale for node-level security agents |
| `kube-bench-eks-job.yaml` | kube-bench Job pinned to `aquasec/kube-bench:v0.17.0@sha256:6ec44f70...` running `--benchmark eks-1.8.0` in `security` |
| `trivy-operator-values.yaml` | Helm values for `trivy-operator` chart `0.39.0` (`trivy:0.77.0`, `compliance.specs` including `eks-cis-1.4`, PSS baseline/restricted, ECR mirror guidance) |
| `compliance-report-template.md` | Redaction-safe report template covering kube-bench, Trivy Operator reports, Kyverno policy reports, Falco findings, and gVisor notes |

## Why a dedicated `security` namespace?

Project 3 enforces `restricted` PSA in `apps` and `baseline` in
`platform`/`observability`. Node-level security tooling does not fit those
profiles:

- **Falco** modern-eBPF DaemonSet mounts `/sys/kernel`, `/host/proc`, and
  container-engine sockets and adds capabilities (`CAP_BPF`, `CAP_PERFMON`,
  `CAP_SYS_PTRACE`, `CAP_SYS_RESOURCE`) even with
  `driver.modernEbpf.leastPrivileged: true`.
- **kube-bench** needs `hostPID: true` and read-only hostPath mounts
  (`/var/lib/kubelet`, `/etc/systemd`, `/etc/kubernetes`).
- **Trivy Operator** node-collector (if enabled for infra assessment) uses
  hostPath mounts. This repo leaves `infraAssessmentScannerEnabled: false` in
  the values file for the application-cluster lab.

`security-namespace.yaml` therefore sets `privileged` PSA on `security` only,
with annotations explaining the rationale. Kyverno policies and webhook
config exclude `security` and `kube-system`; application and sandbox workloads
remain `restricted` in `apps` and `mcp-sandboxed`.

## kube-bench EKS job (operator procedure, not run by CI)

```bash
kubectl apply -f benchmarks/security-namespace.yaml
kubectl delete job -n security kube-bench-eks --ignore-not-found
kubectl apply -f benchmarks/kube-bench-eks-job.yaml
kubectl -n security wait --for=condition=complete job/kube-bench-eks --timeout=10m
kubectl -n security logs job/kube-bench-eks
```

- Image is pinned by tag + digest (`aquasec/kube-bench:v0.17.0`); never use
  the upstream `:latest`.
- Benchmark `eks-1.8.0` is the latest EKS benchmark config shipped in
  kube-bench `v0.17.0` (upstream `job-eks.yaml` still defaults to `eks-1.5.0`).
- EKS-managed control-plane controls are recorded as inherited/NotScored in the
  report template rather than treated as manually fixable failures.
- **NAT-less VPC:** mirror `aquasec/kube-bench:v0.17.0` into ECR and override
  the Job image reference before running in Project 3's private subnets.

## Trivy Operator (CI does the same on a throwaway cluster)

```bash
helm repo add aqua https://aquasecurity.github.io/helm-charts
helm repo update aqua

kubectl apply -f benchmarks/security-namespace.yaml
helm upgrade --install trivy-operator aqua/trivy-operator \
  --version 0.39.0 \
  --namespace security \
  --values benchmarks/trivy-operator-values.yaml

kubectl -n security get pods
kubectl -n security get clustercompliancereport
kubectl -n security get clustercompliancereport eks-cis-1.4 -o yaml
kubectl -n security get vulnerabilityreports,configauditreports,rbacassessmentreports,exposedsecretreports,sbomreports -A
```

- Values pin Trivy `0.77.0`, disable unused storage class creation, keep
  `ignoreUnfixed: false`, enable vulnerability/config/RBAC/exposed-secret/SBOM
  scanning and `eks-cis-1.4` + PSS compliance specs, and disable the hostPath
  node-collector via `infraAssessmentScannerEnabled: false`.
- **NAT-less VPC:** mirror `aquasec/trivy:0.77.0` (and `aquasec/trivy-db`,
  `aquasec/trivy-java-db`, plus `aquasec/node-collector:0.3.1` if infra
  assessment is enabled) into ECR and override `trivy.image`,
  `trivy.dbRegistry`/`dbRepository`, and `nodeCollector` values as shown in
  the comments. The default `mirror.gcr.io` registry is not reachable from
  Project 3's private subnets without NAT/proxy.

## Checkov policy scan

The kube-bench Job carries 11 inline `checkov.io/skipN` annotations documenting
each node-scanner exception (hostPID, hostPath, root/capabilities, and
`CKV2_K8S_6` for the short-lived non-application Job in `security`); the
sandboxed MCP agent pod, RuntimeClass, NetworkPolicies, security namespace,
policies, and hardened demo manifest pass Checkov with 0 failures. CI
`skip_path` excludes only what is insecure on purpose: `policies/tests`, `demo` and
`tests/cluster`. See ADR-002.

## Compliance report template

Use `compliance-report-template.md` for each assessment cycle (initial, after
platform upgrades, or quarterly). Never paste Secret values, kubeconfigs,
tokens, database URLs, AWS account IDs, or personal data into the report or
attachments. Record inherited AWS-managed controls separately from actionable
customer findings, and include tool versions, image digests, and commit SHAs
for reproducibility.
