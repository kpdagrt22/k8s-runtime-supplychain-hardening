# workload-policies

Rules for pods in a Kubernetes cluster, checked by [Kyverno](https://kyverno.io).
After the install they only report. Nothing is blocked until you say so.

| Policy | What it stops |
| --- | --- |
| `disallow-latest-tag` | An image without a fixed version. It can change at any time, and nobody can tell later what was running. |
| `disallow-privileged` | A container that can take over its node: privileged, or in a namespace or on a port of the node. |
| `disallow-hostpath` | A volume with files of the node, such as the credentials of the kubelet. |
| `allowed-registries` | An image from a registry that is not on your list. |
| `verify-origin-<name>` | One of your images that was not built on GitHub from the repository and branch you name. |
| `verify-signatures-<name>` | One of your images that was not signed by a builder you trust. |

The last three need a list from you and are not installed without one.

The policies also check init containers, debug containers (`kubectl debug`) and
[images mounted as a volume](https://kubernetes.io/docs/tasks/configure-pod-container/image-volumes/),
because a container can run programs from such a volume. All except the last
two also look at Deployments, StatefulSets, DaemonSets, Jobs and CronJobs, so `kubectl apply`
shows the problem at once. Without that, the Deployment is accepted, its pods
never start, and the reason is hidden in an event.

If you only need the rules of the
[Pod Security Standards](https://kubernetes.io/docs/concepts/security/pod-security-standards/),
you don't need this chart. Kubernetes can enforce them without Kyverno.

## Install

You need Kyverno 1.20 (chart `3.10.0`). The tests run with this version.

```bash
helm upgrade --install workload-policies oci://ghcr.io/kpdagrt22/charts/workload-policies \
  --version 0.2.0 --namespace kyverno
```

This reports on all namespaces except the ones in `excludedNamespaces`.
`kubectl apply` now prints a warning for a pod that breaks a rule. After about a
minute, this shows which workloads would not start again if the policies blocked:

```bash
curl -fsSLO https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/releases/download/v0.2.0/what-would-break.sh
bash what-would-break.sh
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
- `kubectl debug` works for those pods too, if the image of the debug container
  follows the rules. The exception is a pod with access to files or the network of
  its node: a debug container could use that access.
- If Kyverno does not answer, no new pods can start in the checked namespaces.
  Read
  [the way out](../../docs/from-reporting-to-blocking.md#5-be-ready-for-a-crash-of-kyverno)
  before you need it.

**Where images may come from.** A registry, or a path in it:

```yaml
policies:
  allowedRegistries:
    registries: [ghcr.io/acme, registry.k8s.io, docker.io/library/nginx]
```

`ghcr.io/acme` means everything below it, but not `ghcr.io/acme-fake`. It does not
matter how a pod writes the name: `nginx`, `docker.io/nginx` and
`docker.io/library/nginx` are the same image. If your nodes pull through a mirror
with another name, list the name that is in the pod.

**Which source code your images come from.** If GitHub builds them, this is the
easiest check: there is no key and nothing to sign. Add
[`actions/attest-build-provenance`](https://github.com/actions/attest-build-provenance)
with `push-to-registry: true` to the workflow. It writes a build record: which
repository, which branch or tag, which workflow. Then say what you expect:

```yaml
policies:
  verifyOrigin:
    images:
      - name: shop
        images: [ghcr.io/acme/shop]
        repository: acme/shop
        refs: [refs/heads/main, refs/tags/v*]
        workflow: acme/shop/.github/workflows/release.yml
```

Now nobody can start an image that was built on a laptop, from a branch that nobody
reviewed, or by another workflow. If many repositories share one workflow, name that
one, and its own branches or tags in `workflowRefs`. No workflow yet?
[Ours](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/blob/main/supply-chain/README.md)
builds, scans and signs, for any repository.

The workflow itself writes the record. So whoever can change the workflow on one of
these branches can write what they want. Protect the branches and tags in `refs`.

**Who signs your images.** An image needs a valid signature from one of the
signers of its entry:

```yaml
policies:
  verifySignatures:
    images:
      - name: our-apps
        images: [ghcr.io/acme]
        signers:
          - github:
              workflow: acme/build/.github/workflows/release.yml
              refs: [refs/heads/main, refs/tags/v*]
      - name: kubernetes
        images: [registry.k8s.io]
        signers:
          - identity:
              issuer: https://accounts.google.com
              subject: krel-trust@k8s-releng-prod.iam.gserviceaccount.com
```

A `publicKey` works too. When this policy or the one before blocks, it also replaces the tag in the
pod with the digest of the image that was checked. Kyverno needs access to the
registry; for private images, see `existingImagePullSecrets` in its chart.

Only the images that you list here are checked. Without `allowedRegistries`, a copy
of your image in another registry can start without a signature. So set both.

When it blocks, it looks at pods only. An unsigned image in a Deployment is
refused when its pods start, and `kubectl describe replicaset` shows the reason.
Otherwise Kyverno would write the digest into the Deployment, and Argo CD or Flux
would see a difference to Git that never goes away.

**Exceptions with an end date.** One workload may break one policy, until a day that
you set:

```yaml
exceptions:
  - name: log-agent
    policy: disallow-hostpath
    namespace: shop
    workload: DaemonSet/log-agent
    reason: Reads the logs of the node. The new version will use the API.
    owner: platform-team
    until: "2027-03-31"
```

Reason, owner and end date are required. After that day, what runs keeps running, but
it does not start again. [`what-would-break.sh`](../../scripts/what-would-break.sh)
lists all exceptions, and how many days they have left.

- Kyverno has to allow exceptions, and only in the namespace of this chart. Otherwise
  everybody who may create one in their own namespace could switch off the policies:

  ```bash
  helm upgrade kyverno kyverno/kyverno --version 3.10.0 --namespace kyverno --reuse-values \
    --set features.policyExceptions.enabled=true \
    --set features.policyExceptions.namespace=kyverno
  ```

- An exception also covers a pod that only claims to belong to the workload. Whoever
  may create pods in that namespace can do that.
- Kyverno 1.20.0 [applies an exception after its end](https://github.com/kyverno/kyverno/issues/18150)
  until something changes. So the chart also tells Kyverno to delete it at that time.
  That can take a minute.

**Different rules in one cluster.** Install the chart twice, with another release
name, other namespaces and a `nameSuffix`. For example, block in production and
report everywhere else.

## What it does not do

- Kyverno 1.20 does not replace the tag of an image that is mounted as a volume.
  If the signature policy blocks, write such an image with its digest. With only a
  tag, it is refused.
- A signature shows who signed, and a build record shows where an image comes from.
  Neither shows that it has no vulnerabilities.
- The policies look at a pod when it starts. What happens inside it later is a job
  for [Falco](../../falco-rules/README.md).
