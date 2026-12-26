# workload-policies

Rules for pods in a Kubernetes cluster, checked by [Kyverno](https://kyverno.io).
After the install they only report. Nothing is blocked until you say so.

| Policy | What it stops |
| --- | --- |
| `disallow-latest-tag` | An image without a fixed version. It can change at any time, and nobody can tell later what was running. |
| `disallow-privileged` | A container that can take over its node: privileged, or in a namespace or on a port of the node. |
| `disallow-hostpath` | A volume with files of the node, such as the credentials of the kubelet. |
| `verify-signatures-<name>` | One of your images that was not signed by a builder you trust. |

The policies also check debug containers (`kubectl debug`). The first three check
Deployments, StatefulSets, DaemonSets, Jobs and CronJobs too, so `kubectl apply`
shows the problem at once. Without that, the Deployment is accepted, its pods
never start, and the reason is hidden in an event.

If you only need the rules of the
[Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/),
you don't need this chart. Kubernetes can enforce them without Kyverno.

## Install

You need Kyverno 1.20 (chart `3.10.0`). The tests run with this version.

```bash
helm upgrade --install workload-policies charts/workload-policies --namespace kyverno
```

This reports on all namespaces except the ones in `excludedNamespaces`.
`kubectl apply` now prints a warning for a pod that breaks a rule. After about a
minute, this shows which workloads would not start again if the policies blocked:

```bash
bash scripts/what-would-break.sh
```

[From reporting to blocking](../../docs/from-reporting-to-blocking.md) has the next
steps.

## Settings

[`values.yaml`](values.yaml) explains each setting. A setting with a typo is an
error, so a policy cannot be off by accident.

**Which namespaces.** By name, by label, or all except some:

```yaml
namespaces: [shop, payments]
```

```yaml
namespaceSelector:
  matchLabels:
    environment: production
```

With labels, whoever can change the labels of a namespace can also switch the
policies off for it.

**Report or block.** For all policies, or one at a time:

```yaml
mode: report
policies:
  disallowPrivileged:
    mode: block
```

Things to know before you block:

- What already runs keeps running. It can also get new labels, be scaled, be
  repaired and be deleted. But a pod that restarts on another node is a new pod,
  and it is refused.
- If Kyverno does not answer, no new pods can start in the checked namespaces.
  Read
  [the way out](../../docs/from-reporting-to-blocking.md#5-be-ready-for-a-crash-of-kyverno)
  before you need it.

**Who signs your images.** An image needs a valid signature from one of the
signers of its entry:

```yaml
policies:
  verifySignatures:
    images:
      - name: our-apps
        images: ["ghcr.io/acme/*"]
        signers:
          - github:
              workflow: acme/build/.github/workflows/release.yml
              refs: [refs/heads/main, refs/tags/v*]
      - name: kubernetes
        images: ["registry.k8s.io/*"]
        signers:
          - identity:
              issuer: https://accounts.google.com
              subject: krel-trust@k8s-releng-prod.iam.gserviceaccount.com
```

A `publicKey` works too. When this policy blocks, it also replaces the tag in the
pod with the digest of the image that was checked. Kyverno needs access to the
registry; for private images, see `existingImagePullSecrets` in its chart.

When it blocks, it looks at pods only. An unsigned image in a Deployment is
refused when its pods start, and `kubectl describe replicaset` shows the reason.
Otherwise Kyverno would write the digest into the Deployment, and Argo CD or Flux
would see a difference to Git that never goes away.

**Different rules in one cluster.** Install the chart twice, with another release
name, other namespaces and a `nameSuffix`. For example, block in production and
report everywhere else.

## What it does not do

- Images that you don't list under `verifySignatures` are not checked for a
  signature. That includes a copy of your image in another registry
  ([#21](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/issues/21)).
- A signature shows who signed. It does not show that the image has no
  vulnerabilities.
- The policies look at a pod when it starts. What happens inside it later is a job
  for [Falco](../../falco-rules/README.md).
