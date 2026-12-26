# Falco rules

They raise an alert when a container does what an attacker does after breaking in. They watch any workload, need no other rules, and block nothing.

| Alert | What an attacker would be doing | When it is normal |
| --- | --- | --- |
| **Shell in a container** | Looking around after a break-in, or running commands through a hole in the application ([T1059.004](https://attack.mitre.org/techniques/T1059/004/)) | Somebody uses `kubectl exec`, or the application or a probe starts scripts |
| **Read of a secret in a container** | Looking for passwords and tokens to get further: the Kubernetes token, mounted secrets below `/run/secrets`, the environment of a process, `/etc/shadow` ([T1552.001](https://attack.mitre.org/techniques/T1552/001/), [T1528](https://attack.mitre.org/techniques/T1528/)) | The application talks to the Kubernetes API |
| **Connection to the cloud metadata service** | Asking the machine for its cloud credentials, often by tricking an application into opening an address ([T1552.005](https://attack.mitre.org/techniques/T1552/005/)). You also get the alert if a network policy blocks it. | Agents of the cloud provider |

The first two watch the namespaces you name. The third watches all containers.

## Install

1. In [`values.yaml`](values.yaml), put your namespaces into `watched_namespaces`. The default is `apps`.

2. Install Falco with the rules:

   ```bash
   kubectl apply -f benchmarks/security-namespace.yaml
   helm repo add falcosecurity https://falcosecurity.github.io/charts
   helm upgrade --install falco falcosecurity/falco --version 9.2.2 \
     --namespace security --values falco-rules/values.yaml \
     --set-file 'customRules.rules\.yaml=falco-rules/rules.yaml'
   ```

3. Try it. Take a pod that has a shell:

   ```bash
   kubectl -n apps exec <pod> -- sh -c 'cat /etc/shadow'
   kubectl -n security logs daemonset/falco -c falco
   ```

Watch for a few days. For each alert that is normal, add the name of the container to one of these lists in `values.yaml`:

| List | Turns off |
| --- | --- |
| `containers_that_start_shells` | Shell in a container |
| `containers_that_read_secrets` | Read of a secret in a container |
| `containers_that_use_the_metadata_service` | Connection to the cloud metadata service |

## Send the alerts to somebody

An alert that only sits in a log helps nobody. For Slack, create an [incoming webhook](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks). Anyone who has its address can write to your channel, so it goes into a Secret:

```bash
read -rsp "Address of the webhook: " address
kubectl -n security create secret generic falco-alerts \
  --from-literal=SLACK_WEBHOOKURL="${address}"
helm upgrade falco falcosecurity/falco --version 9.2.2 \
  --namespace security --values falco-rules/values.yaml \
  --values falco-rules/alerts-slack.yaml \
  --set-file 'customRules.rules\.yaml=falco-rules/rules.yaml'
```

This uses [Falcosidekick](https://github.com/falcosecurity/falcosidekick), which also knows PagerDuty, Splunk, Elasticsearch, Datadog and many others. Put the settings of your tool into the Secret instead, under the names from its [documentation](https://github.com/falcosecurity/falcosidekick/tree/master/docs/outputs).

## When an alert comes

1. **Was it one of you?** The alert names the pod, the container and the command. `kubectl exec` is in the audit log of the Kubernetes API as `pods/exec`, with the user. Without an entry there, the application itself probably did it.
2. **Cut the pod off, but keep it.** Remove its labels, so that its Service and Deployment let go of it and a new one starts. Then block its network with a NetworkPolicy. If you delete the pod, the traces are gone.
3. **Replace the secrets it had:** its Kubernetes token, its environment, and what is mounted in it. After a call to the metadata service, also the credentials of the machine.
4. **Find the hole** in the application before you delete the pod.

## Limits

- **An attacker who knows the rules can avoid them,** for example with a shell under another name. The rules find the usual first steps.
- **A shell that starts a container is only an alert if it has a terminal,** as with `kubectl debug -it`. Many images start with a shell script, which has none. The [policies](../charts/workload-policies/README.md) decide which images may start.
- **Mounted secrets in other places** than `/run/secrets` and `/var/run/secrets` are not watched.
- **Falco sees little inside a gVisor sandbox,** because gVisor handles most system calls itself. The [sandbox](../sandboxing/README.md) relies on its network rules instead.
- **Falco needs access to the node.** It runs in the namespace `security`, which allows that. Do not run applications there.

## Tests

- [`tests/detect.sh`](tests/detect.sh) starts Falco on your own kernel (Linux or Docker Desktop), attacks four containers and checks the alerts, also that there are none where there should be none. It takes about 20 seconds.
- [`tests/cluster/run.sh`](../tests/cluster/run.sh) installs it in a cluster as described above, attacks two workloads and checks that the alerts arrive. A small web server stands in for Slack.
- `falco --validate` checks the rules, and refuses [a wrong one](tests/invalid-rule.yaml).
