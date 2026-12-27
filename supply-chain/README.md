# Build images that the policies accept

[`build-image.yml`](../.github/workflows/build-image.yml) is a GitHub workflow for any repository. It builds an image, lists its contents, scans it, pushes it to `ghcr.io` and signs it. You store no key and no password.

## Use it

Put this into `.github/workflows/image.yml` of your repository, and change the name of the image:

```yaml
name: Image
on:
  pull_request:
  push:
    branches: [main]
    tags: ["v*"]

jobs:
  image:
    permissions:
      contents: read
      packages: write
      id-token: write
      attestations: write
    uses: kpdagrt22/k8s-runtime-supplychain-hardening/.github/workflows/build-image.yml@v0.2.0
    with:
      image: ghcr.io/acme/shop
```

A tag can move. For real use, replace `v0.2.0` with the commit behind it: `gh api repos/kpdagrt22/k8s-runtime-supplychain-hardening/commits/v0.2.0 --jq .sha`. Then nobody can change your build without you, and that includes me.

A pull request only builds and scans. After a push, you get the image with the commit as its tag:

| Step | What you get |
| --- | --- |
| Build | An image for one or more platforms, first only in a folder |
| List the contents | An SBOM (SPDX) for each platform |
| Scan | The build stops at a known `CRITICAL` vulnerability, before anything is pushed |
| Push | Exactly the image that was scanned, with the same digest |
| Sign | A signature, a signed record of the origin (SLSA provenance) and the signed SBOMs, all next to the image |

The Dockerfile runs in a job that cannot sign. Signing is in a second job, which runs nothing of yours and signs only the image that the first job pushed.

| Setting | Default | |
| --- | --- | --- |
| `image` | | Name on `ghcr.io`, without a tag |
| `context`, `file` | `.` and its `Dockerfile` | What to build |
| `platforms` | `linux/amd64` | For example `linux/amd64,linux/arm64` |
| `build-args` | | One `NAME=value` on each line. No secrets, they stay in the image. |
| `tag` | the commit | |
| `severity` | `CRITICAL` | What stops the build, for example `HIGH,CRITICAL` |
| `ignore-unfixed` | `false` | Go on if there is no fixed version yet |
| `push` | not for pull requests | |

The outputs `image` (with the digest) and `digest` are for your next job, for example a deployment.

## Accept only these images

This is the setting for the [policies](../charts/workload-policies/README.md):

```yaml
policies:
  verifyOrigin:
    images:
      - name: shop
        images: [ghcr.io/acme/shop]
        # Your source code:
        repository: acme/shop
        refs: [refs/heads/main, refs/tags/v*]
        # The workflow that built it, and what you wrote after the "@" above. For a
        # commit, only the commit.
        workflow: kpdagrt22/k8s-runtime-supplychain-hardening/.github/workflows/build-image.yml
        workflowRefs: [refs/tags/v0.2.0]
```

> **Use `verifyOrigin` here, not only `verifySignatures`.** The signature names the workflow, not the repository that used it. Everybody can use this workflow, so everybody can get a signature with this name. Only the record of the origin says that the image comes from *your* source code.

## Check an image by hand

```bash
image=ghcr.io/acme/shop@sha256:...

gh attestation verify "oci://${image}" --repo acme/shop \
  --signer-workflow kpdagrt22/k8s-runtime-supplychain-hardening/.github/workflows/build-image.yml

cosign verify "${image}" \
  --certificate-identity-regexp '^https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/\.github/workflows/build-image\.yml@' \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com \
  --certificate-github-workflow-repository acme/shop
```

## Limits

- **Only `ghcr.io`,** because that needs no stored password.
- **The scan finds known vulnerabilities** on the day of the build. An image gets older, so scan what runs as well.
- **A clean scan and a signature do not say that the code is good.** They say where it comes from.
- Private images work, but the policies then need access to your registry, see `existingImagePullSecrets` in the chart of Kyverno.

## The demo image

[`demo-app`](demo-app/) is a small service without root rights and without a shell. [`supply-chain.yml`](../.github/workflows/supply-chain.yml) builds it with the workflow above, and then checks signature, origin and contents like somebody who wants to use it. [`kubernetes.yaml`](demo-app/kubernetes.yaml) shows how to run it with few rights.

`scripts/` has the same steps for your own computer: [`generate-sbom.sh`](scripts/generate-sbom.sh), [`scan-image.sh`](scripts/scan-image.sh) and [`verify-signature.sh`](scripts/verify-signature.sh). They need Syft, Trivy and Cosign.
