# k3s and ArgoCD

Single-node k3s on the host (`ansible/roles/k3s`), ArgoCD inside it, everything
else pulled from `clusters/homelab` on `main`.

| What | Where |
| --- | --- |
| k3s version, kubelet reservations, Traefik ports | `ansible/roles/k3s/defaults/main.yml` |
| kubeconfig on the admin machine | `~/.kube/homehub.yaml` (context `homehub`, admin certificate: never commit it) |
| ArgoCD chart version and values | `clusters/homelab/apps/argocd.yaml`, `clusters/homelab/manifests/argocd/values.yaml` |
| Cluster age key (KSOPS) | `ansible/group_vars/homehub/argocd.sops.yml` → Secret `argocd/sops-age` |
| Applications | `clusters/homelab/apps/*.yaml` (app of apps: `clusters/homelab/bootstrap/root-app.yaml`) |

URLs (port 8443 until Phase 3 moves Traefik to 443):

- ArgoCD: `https://argocd.home.francesconicotra.com:8443` (login through Authelia, see [authelia.md](authelia.md))
- Smoke test: `https://whoami.home.francesconicotra.com:8443`

## Build from scratch

Prerequisites, once per Cloudflare account:

1. DNS record `*.home` → `192.168.1.253`, type A, **DNS only** (grey cloud).
   LAN devices resolve through it; VPN clients get the same answer from dnsmasq.
2. API token: My Profile → API Tokens → *Create token* → template *Edit zone DNS*,
   Zone Resources: *Include / Specific zone / francesconicotra.com*. Copy it, then:

   ```bash
   pbpaste | tr -d '\n' | jq -Rs . | sops set --value-stdin clusters/homelab/manifests/cluster-config/cloudflare-api-token.sops.yaml '["stringData"]["api-token"]'
   ```

   Then clear the clipboard (copy anything else).

Then (first build: 2026-12-04, about 15 minutes end to end):

```bash
cd ansible
ansible-playbook site.yml --tags k3s --check --diff -K   # dry run
ansible-playbook site.yml --tags k3s -K                  # k3s, UFW rules, kubeconfig
ansible-playbook argocd-bootstrap.yml                    # ArgoCD + age key + root app (no sudo)
```

From here on, a push to `main` is a deploy. ArgoCD polls every 3 minutes (measured: about 2 minutes from push to the new pod answering).

## Checks

| Check | Command (on the admin machine) | Healthy |
| --- | --- | --- |
| Node | `kubectl --context homehub get nodes` | `Ready` |
| Apps | `kubectl --context homehub -n argocd get applications` | all `Synced` and `Healthy` |
| Certificate | `kubectl --context homehub -n kube-system get certificate wildcard-home` | `READY True` |
| TLS from a client | `curl -sv https://whoami.home.francesconicotra.com:8443 2>&1 \| grep -e issuer -e Name:` | issuer Let's Encrypt, `Name: homehub-gitops-…` |
| Memory | `kubectl --context homehub top node` | well under the allocatable memory |

A Certificate stuck in `False`: `kubectl -n kube-system describe certificaterequest,order,challenge`.
The usual causes are a token without DNS edit rights on the zone, or a token that
was never filled in (the placeholder is `REPLACE_WITH_THE_TOKEN`).

An Application stuck in `Unknown` with `error decrypting file`: the Secret
`argocd/sops-age` is missing or holds another key. Re-run `argocd-bootstrap.yml`.

## Secrets: who can read what

`.sops.yaml` encrypts `clusters/**/*.sops.yaml` for two age recipients:
the admin key (on the admin machine) and the cluster key (inside the cluster).
Ansible secrets are encrypted for the admin key only, so a compromised cluster
does not expose the WireGuard keys or the DuckDNS token.
Both keys are post-quantum (`age1pq1…`); KSOPS v4.5.1 reads them (tested locally
with the cluster key alone before the first bootstrap).

Rotate the cluster key: generate a new one into `argocd.sops.yml`, replace the
second recipient in `.sops.yaml`, run `sops updatekeys` on every
`clusters/**/*.sops.yaml`, push, then re-run `argocd-bootstrap.yml`.

## Break glass

ArgoCD is down or a bad commit broke it: the cluster keeps running what it had.
Use `kubectl --context homehub` directly, fix the commit, and if ArgoCD itself
does not come back, re-run `argocd-bootstrap.yml`: it reinstalls the same chart
with the same values.

Stop the whole cluster (host services are not affected): `sudo systemctl disable --now k3s`
on the server, then reboot. The unit uses `KillMode=process`, so stopping it alone
leaves the pods running.
