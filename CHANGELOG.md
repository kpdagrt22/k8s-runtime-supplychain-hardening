# Changelog

## 0.2.0

Build images that the policies accept, from any repository.

**Before you upgrade:** the policies, the Falco rules and their settings are the same as in 0.1.0, so there is nothing to change.

- **Build images that the policies accept, from any repository.** [A GitHub workflow](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.2.0/supply-chain/README.md) builds, lists the contents, scans, pushes and signs, for one or more platforms and without a stored key. The part that runs your Dockerfile cannot sign. The docs show the few lines for your repository, and the matching setting for the policies. (#10)
- The old `supply-chain.yml` can no longer be called from other repositories. It only ever built the demo image.

Tested with Kubernetes 1.35, 1.36 and 1.37 (k3s), Kyverno 1.20.0 and Falco 0.45.2. It is still a lab project that nobody outside has reviewed. Read the [limits](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.2.0/README.md#limits) first.

GitHub signed a record of the build for each file and for the chart:

```bash
gh attestation verify workload-policies-0.2.0.tgz -R kpdagrt22/k8s-runtime-supplychain-hardening
gh attestation verify oci://ghcr.io/kpdagrt22/charts/workload-policies:0.2.0 -R kpdagrt22/k8s-runtime-supplychain-hardening
```

## 0.1.0

The first release. See which workloads break your security rules before you block anything. Then block, sandbox and watch.

It is a tested lab project: CI installs it in a real cluster and attacks it with every change. No company uses it yet, it never ran on EKS, and nobody outside has reviewed it. Read the [limits](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/README.md#limits) first.

### Policies

For Kyverno 1.20, as a Helm chart. They only report until you say "block":

```bash
helm upgrade --install workload-policies oci://ghcr.io/kpdagrt22/charts/workload-policies \
  --version 0.1.0 --namespace kyverno
```

- **Six rules:** no image without a fixed version, no containers that can take over the node, no files of the node, only registries you name, only images built from your own source code, and only images signed by somebody you trust.
- **`what-would-break.sh`** lists the workloads that would not start again if the policies blocked, with owner and reason.
- **Exceptions with an end date** for single workloads. The list shows how many days each one has left.
- Debug containers and images mounted as a volume are checked too.

[Settings](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/charts/workload-policies/README.md), and [the way from reporting to blocking](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/docs/from-reporting-to-blocking.md).

### Falco rules

Three rules for any workload: a shell in a container, the read of a secret, and a call to the metadata service of the cloud. [The guide](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/falco-rules/README.md) says what each alert means and what to do, and how to send them to Slack.

### Also in the repository

- [A gVisor sandbox](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/sandboxing/README.md) with network rules, for code that you do not trust
- [A GitHub workflow](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/supply-chain/README.md) that scans and signs an image
- [CIS benchmark and a report template](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/v0.1.0/benchmarks/README.md)

### Tested with

Kubernetes 1.35, 1.36 and 1.37 (k3s), Kyverno 1.20.0, Falco 0.45.2.

### Check the files

GitHub signed a record of the build for each file and for the chart:

```bash
gh attestation verify workload-policies-0.1.0.tgz -R kpdagrt22/k8s-runtime-supplychain-hardening
gh attestation verify oci://ghcr.io/kpdagrt22/charts/workload-policies:0.1.0 -R kpdagrt22/k8s-runtime-supplychain-hardening
```
