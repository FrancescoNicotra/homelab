# Authelia

Single sign-on with a second factor in front of the apps in k3s.
Portal: `https://auth.home.francesconicotra.com:8443` (port 8443 until Phase 3).

| What | Where |
| --- | --- |
| Configuration (access rules, sessions, bans) | `clusters/homelab/manifests/authelia/files/configuration.yml` |
| Users, password hashes, random keys | `clusters/homelab/manifests/authelia/secrets.sops.yaml` (SOPS, never by hand) |
| Database (TOTP secrets, passkeys, bans) and one-time codes | PVC `authelia/authelia-data`, under `/srv/k3s-data` on the host |
| Protect an app | a `Middleware` named `authelia` in the app's namespace (copy `clusters/homelab/manifests/whoami/middleware.yaml`) and the Ingress annotation `traefik.ingress.kubernetes.io/router.middlewares: <namespace>-authelia@kubernetescrd` |

Groups: `admins` (Francesco: everything, ArgoCD included) and `family` (Francesco and Erica:
every app except ArgoCD). Everything else is denied. Every rule asks for a password and a second factor.

## Users

Add a user, or change a password, email or groups. The person the account
belongs to types the password; it is hashed with argon2id on the admin machine
and only the hash, encrypted, reaches git:

```bash
scripts/authelia-user.sh francesco "Francesco" admins,family
scripts/authelia-user.sh erica "Erica" family
git add clusters/homelab/manifests/authelia/secrets.sops.yaml && git commit -m "Update Authelia users" && git push
```

ArgoCD restarts Authelia with the new Secret within about 3 minutes (the Secret name
carries a hash of its content). Sessions survive the restart.

Remove a user: `sops clusters/homelab/manifests/authelia/secrets.sops.yaml` opens the
decrypted file in your editor; delete the user's entry from the `users_database.yml`
JSON, save, commit and push.

## Register the second factor (first login)

1. Open the portal, log in with the password.
2. Choose *Register device*: a TOTP app (2FAS, Aegis, Google Authenticator) or a passkey.
3. Authelia asks for a one-time code. There is no mail server: the code is written to a file.
   Read the latest one with:

   ```bash
   kubectl --kubeconfig ~/.kube/homehub.yaml -n authelia exec deploy/authelia -- tail -n 20 /data/notification.txt
   ```

Register two factors per person (for example a TOTP app and a passkey), so losing
a phone does not lock anyone out.

## Checks

| Check | Command | Healthy |
| --- | --- | --- |
| Pod | `kubectl --kubeconfig ~/.kube/homehub.yaml -n authelia get pods` | `1/1 Running` |
| Logs | `kubectl --kubeconfig ~/.kube/homehub.yaml -n authelia logs deploy/authelia` | no `level=error` |
| Protection | `curl -s -o /dev/null -w '%{http_code} %{redirect_url}\n' https://whoami.home.francesconicotra.com:8443` | `302` to `https://auth.home…` |

## Troubleshooting

- *User banned* after three wrong passwords: it lifts after an hour. To lift it now:
  `kubectl … -n authelia exec deploy/authelia -- authelia storage bans user revoke --config /config/configuration.yml <username>`
  (`kubectl exec` inherits the pod's environment, so the storage key is available).
- *Lost second factor*: `kubectl … -n authelia exec deploy/authelia -- authelia storage user totp delete <username> --config /config/configuration.yml`,
  then register again.
- Authelia down: every protected app answers 401/500. Use `kubectl` (it does not go
  through Authelia) to read the logs. Break glass for one app: remove the
  middleware annotation from its Ingress in a commit.

## Secrets

`scripts/authelia-secrets.sh` fills `session_secret`, `storage_encryption_key` and
`reset_password_jwt_secret` once, with 64 random bytes each, and never overwrites them.

- Rotating `session_secret` logs everyone out. Set the value back to `REPLACE_ME` with
  `sops set` and run the script.
- `storage_encryption_key` encrypts the TOTP secrets in the database: a new key makes them
  unreadable. Rotate it only with `authelia storage encryption change-key` inside the pod,
  then store the same new key in the Secret.
