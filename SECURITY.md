# Security Policy

## Supported Versions

This repository is under active development. Security fixes are applied to the latest commit on `main`; older commits and downstream forks are not supported.

| Version | Supported |
| --- | --- |
| `main` (latest) | :white_check_mark: |
| Older commits / forks | :x: |

## Reporting a Vulnerability

**Do not open a public issue, discussion, or pull request for suspected vulnerabilities.**

Report privately through GitHub Private Vulnerability Reporting:

1. Open the repository's **Security** tab and select **Report a vulnerability**:
   <https://github.com/kpdagrt22/k8s-runtime-supplychain-hardening/security/advisories/new>
2. Include the affected component, reproduction steps or proof of concept, potential impact, and any suggested remediation.

Please redact AWS account IDs, account-specific ARNs, credentials, kubeconfigs, tokens, private keys, and any personal or customer data. If a credential may have been exposed, revoke or rotate it immediately before sharing details.

### What to Expect

- Acknowledgement within **3 business days**.
- Initial triage and severity assessment within **7 business days**.
- Coordinated disclosure after a fix or mitigation is available. We will credit reporters who wish to be acknowledged.
- No bug bounty or monetary compensation is currently offered.

## Scope

**In scope:** CI workflows, Kyverno policies and tests, supply-chain build/SBOM/scanning/signing configuration, Falco rules and values, gVisor/sandboxing manifests and node configuration, benchmark jobs and values, helper scripts, and documentation maintained in this repository.

**Out of scope:** Vulnerabilities in Kubernetes, Kyverno, Falco, Trivy, Syft, Cosign, gVisor, AWS, or other third-party projects; findings requiring compromised credentials or prior cluster access; social engineering; and denial-of-service testing against deployed environments.

## Supply-Chain and Secrets Hygiene

- No AWS access keys, account IDs, private keys, kubeconfigs, OAuth tokens, database passwords, or environment-specific credentials may be committed.
- Container signing uses keyless OIDC (Sigstore Fulcio/Rekor) through GitHub Actions; no long-lived signing private keys are stored in this repository or its secrets.
- Trivy, Syft, Cosign, Kyverno, Falco, and kube-bench versions are pinned to verified releases or 40-character GitHub Action commit SHAs; CI validates the demos and policies statically.
- GitHub secret scanning, push protection, Dependabot alerts, Gitleaks in CI, and pre-commit hygiene guard against accidental credential commits.
