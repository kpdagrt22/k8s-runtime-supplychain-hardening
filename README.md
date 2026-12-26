# Kubernetes Runtime and Supply-Chain Hardening

**See which workloads break your security rules before you block anything. Then block, sandbox and watch.**

[![CI](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/ci.yml/badge.svg)](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/ci.yml)
[![Supply Chain](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/supply-chain.yml/badge.svg)](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/supply-chain.yml)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

Security policies are risky in a cluster that is already in use: what breaks a rule does not start again after the next restart. Here you first get a list of those workloads, with the team and the reason.

| You want to | What you get |
| --- | --- |
| Only start images from registries you know, built from your own source code and signed | [Policies as a Helm chart](charts/workload-policies/README.md). They only report until you say "block", and know exceptions with an end date. |
| Know what would stop working | [One command that lists it](docs/from-reporting-to-blocking.md) |
| Run code that you do not trust, such as an AI agent | [A gVisor sandbox with network rules](sandboxing/README.md) |
| Notice a break-in | [Falco rules](falco-rules/README.md) for a shell, a read of a secret and a call to the metadata service of the cloud, sent to Slack or your SIEM |
| Build images that pass these checks | [A GitHub workflow for any repository](supply-chain/README.md): list of contents (SBOM), scan, signature and a record of the origin |
| Give an auditor evidence | [CIS benchmark, regular scans and a report template](benchmarks/README.md) |

Each part works without the others.

> **Status: a tested lab project.** CI installs it in a real cluster and attacks it with every change. But no company uses it yet, it never ran on EKS, and nobody outside has reviewed it. Read the [limits](#limits) first.

## Try it

You need Docker with Compose 2.23.1 or newer, about 3 GB of free memory and five minutes. It opens no ports.

```bash
git clone https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening.git
cd k8s-runtime-supplychain-hardening
docker compose -f demo/compose.yaml run --rm demo
```

This starts a Kubernetes cluster in a container, with five workloads of a team that never had any rules. The output, shortened:

```text
Which workloads would not start again if the policies blocked?

  WORKLOAD             PODS  OWNER     POLICY                      WHY
  DaemonSet/log-agent  1     platform  disallow-hostpath           hostPath volumes are not allowed: logs
  Deployment/checkout  2     payments  disallow-latest-tag         Images need a fixed tag or a digest: ...
  Deployment/invoices  1     payments  verify-signatures-demo-app  Images from ... need a signature ...
  Deployment/search    1     catalog   allowed-registries          Images from this registry are not allowed: ...

Now the policies block
  Everything that runs keeps running             checkout, invoices, log-agent, search, website

Try to start something bad
  An image without a fixed version               REFUSED by disallow-latest-tag
  An image from Docker Hub                       REFUSED by allowed-registries
  Our image, but nobody signed it                REFUSED by verify-signatures-demo-app
  The same image, hidden in a volume             REFUSED by verify-signatures-demo-app
  A container that can take over the node        REFUSED by disallow-privileged
  A debug container in a running pod             REFUSED by allowed-registries
  Our image, signed by our build                 STARTED

The night after: all pods restart
  Came back                                      website
```

The cluster keeps running, so you can look around in it (`docker compose -f demo/compose.yaml run --rm demo bash`). Remove it with:

```bash
docker compose -f demo/compose.yaml down --volumes
```

## Use it in your cluster

This only reports, and blocks nothing. You need `helm`, `kubectl`, `jq` and Kyverno 1.20. If you already have Kyverno, leave out the first two commands.

```bash
helm repo add kyverno https://kyverno.github.io/kyverno
helm upgrade --install kyverno kyverno/kyverno --version 3.10.0 \
  --namespace kyverno --create-namespace --wait --timeout 10m
helm upgrade --install workload-policies oci://ghcr.io/kpdagrt22/charts/workload-policies \
  --version 0.1.0 --namespace kyverno
```

After about a minute, see what would break:

```bash
curl -fsSLO https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/releases/download/v0.1.0/what-would-break.sh
bash what-would-break.sh
```

[From reporting to blocking](docs/from-reporting-to-blocking.md) has the next steps, and the way back if something goes wrong. To check your images as well, list your registries and who signs: [settings of the chart](charts/workload-policies/README.md#settings).

## How the parts work together

```mermaid
flowchart LR
  B["Build<br/>scan and sign"] --> R["Registry"]
  R --> P{"Policies<br/>(Kyverno)"}
  P -->|"breaks a rule"| X["Refused"]
  P -->|"your own code"| N["Pod"]
  P -->|"code you do not trust"| S["Pod in a gVisor sandbox,<br/>may only talk to the gateway"]
  N -.->|"shell, secret, metadata service"| F["Alert (Falco)"]
```

A policy looks at a pod when it starts. The sandbox limits what the pod can do after that, and Falco sees what the policies cannot.

## What is tested

| Test | What it shows |
| --- | --- |
| [`tests/cluster/run.sh`](tests/cluster/run.sh), in a real cluster (k3s). With every change on Kubernetes 1.36 and Kyverno 1.20, and [each week](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/actions/workflows/versions.yml) also on 1.35, on 1.37 and with the newest Kyverno | Old workloads survive the switch to blocking, and the list of what would break is right. Attacks are refused or raise an alert. The sandbox cannot reach the metadata service or the Kubernetes API. If Kyverno crashes, other namespaces do not notice. |
| [`scripts/test-policies.sh`](scripts/test-policies.sh), without a cluster | Each rule accepts and refuses the right pods, and the chart refuses wrong settings |
| [`falco-rules/tests/detect.sh`](falco-rules/tests/detect.sh), on a real kernel | The rules raise the alerts they promise, and none for what you listed as normal |
| [`tests/readme.sh`](tests/readme.sh) | Every command on this page works |

**Not tested:** EKS, including the script that installs gVisor on its nodes (CI runs it on Ubuntu). The CIS benchmark job. Clusters with more than one node.

## Limits

- **If Kyverno does not answer, no new pods start** in the namespaces where the policies block. The guide has [the way out](docs/from-reporting-to-blocking.md#5-be-ready-for-a-crash-of-kyverno), and it is tested.
- **An administrator can switch it off.** Whoever may change Kyverno, the policies or the labels of a namespace can get around the rules.
- **A signature shows who built an image,** not that it has no vulnerabilities.
- **The Falco rules find the usual first steps of an attacker,** not every one. [Their limits](falco-rules/README.md#limits) say what they miss.
- **Falco sees little inside a sandbox.** gVisor handles most system calls itself, and Falco looks at those of the node.

## More

- [Install everything on an EKS cluster](docs/platform.md), also without internet access
- [Settings and tests of the policies in this repository](policies/README.md)
- Decisions: [supply chain and policies](docs/adr/ADR-001-supply-chain-and-admission-policies.md), [sandbox, Falco and benchmarks](docs/adr/ADR-002-runtime-security-sandboxing-and-benchmarks.md), [tests](docs/adr/ADR-003-red-team-verification-and-portfolio-synthesis.md)
- [Which topics of the CKS exam are in here](docs/cks.md)

It belongs to three other projects that also work alone: a [gateway](https://github.com/kpdagrt22/mcp-oauth21-security-gateway) that decides which tools an AI agent may call, an [EKS platform](https://github.com/kpdagrt22/eks-gitops-platform-blueprint) to run it on, and an [AWS account setup](https://github.com/kpdagrt22/aws-zero-trust-landing-zone-tf) below that.

Found a mistake, or does it not work in your cluster? [Open an issue](https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/issues/new/choose). For your own changes, see [CONTRIBUTING.md](CONTRIBUTING.md), and for security problems [SECURITY.md](SECURITY.md).

[Apache License 2.0](LICENSE)
