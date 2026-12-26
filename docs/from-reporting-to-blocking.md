# From reporting to blocking

How to bring the policies of
[`charts/workload-policies`](../charts/workload-policies/README.md) into a cluster
that is already in use, without an outage. CI runs these steps against a real
cluster ([`tests/cluster/run.sh`](../tests/cluster/run.sh)).

## 1. Install, and only report

```bash
helm upgrade --install workload-policies oci://ghcr.io/kpdagrt22/charts/workload-policies \
  --version 0.1.0 --namespace kyverno
```

Nothing is refused. Whoever applies a manifest that breaks a rule gets a warning:

```console
$ kubectl apply -f shop.yaml
Warning: Policy disallow-latest-tag failed: Images need a fixed tag or a digest: nginx
deployment.apps/shop created
```

## 2. Ask what would break

This command only reads. It needs `kubectl` and `jq`:

```console
$ curl -fsSLO https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/releases/download/v0.1.0/what-would-break.sh
$ bash what-would-break.sh --owner-label team
NAMESPACE  WORKLOAD              PODS  OWNER     POLICY               WHY
legacy     CronJob/once-a-year   0     shop      disallow-latest-tag  Images need a fixed tag or a digest: registry.k8s.io/pause
legacy     DaemonSet/node-files  1     shop      disallow-hostpath    hostPath volumes are not allowed: logs
legacy     Deployment/latest     2     checkout  disallow-latest-tag  Images need a fixed tag or a digest: registry.k8s.io/pause:latest

Checked 8 pods and what creates them against 4 policies.
No policy blocks yet.
3 workloads would not start again.
```

- It names what a person has to change, for example the Deployment and not its
  pods. A CronJob is on the list even if it has no pods right now.
- `--owner-label` shows whom to ask. It reads that label from the pod, or else
  from its namespace.
- If Kyverno has not checked everything yet, it says so. Then wait a minute and
  run it again.
- `--json` is for scripts. The exit code is 0 if nothing would break, 1 if
  something would, and 2 if it cannot tell.

It sees what is in the cluster now. A Job that your pipeline creates once a week
is only on the list while it runs. So let the policies report for as long as your
longest cycle, for example a month.

## 3. Repair, or leave out

Most entries need a small change in a manifest. Node tools such as log collectors
often need files of the node. Put them into their own namespace and add it to
`excludedNamespaces`.

If a team needs more time for one workload, give it an
[exception with an end date](../charts/workload-policies/README.md#settings). Then you
can already block everything else, and nobody forgets the rest: the list from step 2
also shows each exception, its owner, and how many days are left.

## 4. Block one policy at a time

Begin with a policy that has no entries on the list, and with the least important
environment:

```yaml
mode: report
policies:
  disallowPrivileged:
    mode: block
```

What already runs keeps running. It is only refused when it starts again, for
example after a node was replaced. To find out during the day and not at night,
restart the workloads yourself: `kubectl rollout restart deployment --namespace shop`.

To see what is refused:

```bash
kubectl get events --all-namespaces --field-selector reason=FailedCreate
```

To go back, set the mode to `report`. It works for the next pod.

## 5. Be ready for a crash of Kyverno

If a policy blocks and Kyverno does not answer, no new pods can start in the
checked namespaces. Other namespaces are not affected. Run at least three replicas
of the admission controller in production (`admissionController.replicas` in the
Kyverno chart).

You cannot switch back to `report` in that moment, because Kyverno also has to
accept changes of its policies. This is the way out:

```bash
kubectl delete validatingwebhookconfigurations,mutatingwebhookconfigurations \
  --selector webhook.kyverno.io/managed-by=kyverno
```

Now everything can start, and **nothing is checked**. Kyverno creates these again
when it starts, and then it blocks again.
