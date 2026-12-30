# Secrets

All secrets of the cluster are in 1Password. None are in Git, not even encrypted.

| What | 1Password vault | Who reads it |
|------|-----------------|--------------|
| Kubernetes Secrets | The homelab vault | The 1Password operator in the cluster |
| `talos-secrets`, the backup of the cluster's keys | A vault the operator can't read | The admin, see [talos/UPGRADE.md](../talos/UPGRADE.md) |
| The token of the operator | A vault the operator can't read | The admin, to create the Secret below |

GitHub Actions doesn't use 1Password: see [terraform/README.md](../terraform/README.md).

## How it works

The [1Password operator](https://www.1password.dev/k8s/operator) (`kubernetes/core/onepassword-operator`)
creates a Kubernetes Secret from every `OnePasswordItem`:

- The Secret gets the name, namespace and labels of the `OnePasswordItem`. The field names of the
  1Password item are its keys.
- The operator signs in with a service account that can only read the homelab vault.
- It checks 1Password for changes every hour. Every check costs 2 to 3 API calls per item, and some
  1Password plans allow only 1,000 calls a day.
- If 1Password can't be reached, the Secrets stay as they are.

## Create the operator's token

This Secret has to be created by hand, before ArgoCD deploys the operator:

```bash
kubectl create namespace onepassword
op read -n "op://<vault>/<item>/credential" | kubectl create secret generic \
  onepassword-service-account-token --namespace onepassword --from-file=token=/dev/stdin
```

If you replace the token, delete the Secret, create it again, and restart the operator:

```bash
kubectl rollout restart deployment onepassword-connect-operator -n onepassword
```

## Add a secret

1. Create an item in the homelab vault. Give each field the name of a key in the Secret.
2. Get the IDs of the vault and the item, for example from `op item list --vault <vault> --format json`.
   IDs aren't secret, and they save API calls.
3. Add a `OnePasswordItem` to the `templates/` of the app:

   ```yaml
   apiVersion: onepassword.com/v1
   kind: OnePasswordItem
   metadata:
     name: my-secret
     annotations:
       # Before the app, which needs the Secret to start.
       argocd.argoproj.io/sync-wave: "-1"
   spec:
     itemPath: vaults/<vault ID>/items/<item ID>
   ```

An item gets its own ArgoCD app when another app needs the Secret first, or when the app's chart isn't in
this repo. See `kubernetes/core/cloudflared/onepassword-application.yaml`.

## Change a secret

1. Change the field in 1Password. The Secret follows within the hour. To do it right away:

   ```bash
   kubectl annotate onepassworditem <name> -n <namespace> homelab/refresh="$(date +%s)" --overwrite
   ```

2. Restart the app. Most apps only read their secrets when they start:

   ```bash
   kubectl rollout restart deployment <name> -n <namespace>
   ```

The login secrets of ArgoCD and Grafana are in two items each: their own, and `authentik-secrets`.
Change both.

## Which secrets there are

| Item | Namespace | Used for | Where it comes from |
|------|-----------|----------|---------------------|
| `alertmanager-heartbeat` | observability | Ping URL of the external heartbeat check | The heartbeat service |
| `alertmanager-telegram` | observability | Telegram alerts | Telegram's BotFather |
| `argocd-oidc-secret` | argocd | ArgoCD login through Authentik | Random value |
| `authentik-secrets` | authentik | Authentik, its database and its OIDC clients | Random values |
| `cloudflare-api-token` | cert-manager | DNS challenge for certificates | Cloudflare API token with Zone:DNS:Edit |
| `cloudflared-credentials` | cloudflared | Public Cloudflare tunnel | `~/.cloudflared/<tunnel ID>.json`, after `cloudflared tunnel create` |
| `gatus-malo-endpoints-repo` | argocd | Access to the private repo with Malo's checks | GitLab |
| `gatus-malo-telegram` | gatus-malo | Telegram alerts for Malo | Telegram's BotFather |
| `grafana-admin` | observability | Grafana admin and its login through Authentik | Random values |
| `grafana-malo` | gatus-malo | Grafana for Malo: admin and Cloudflare data | Random values and a Cloudflare API token |
| `grafana-malo-tunnel` | gatus-malo | Cloudflare tunnel for Malo's Grafana | `cloudflared tunnel create` |
| `homepage-secrets` | media | API keys for the Homepage widgets | The settings of each app |
| `operator-oauth` | tailscale | Tailscale operator | Tailscale OAuth client |

The keys in a Secret, without their values:

```bash
kubectl describe secret <name> -n <namespace>
```

## Troubleshooting

An app that waits for a Secret, or an item that ArgoCD shows as degraded:

```bash
# The state and the error message of each item
kubectl get onepassworditem -A -o custom-columns='NAMESPACE:.metadata.namespace,NAME:.metadata.name,READY:.status.conditions[0].status,MESSAGE:.status.conditions[0].message'

kubectl logs -n onepassword deploy/onepassword-connect-operator
```

- **`rate limit exceeded`:** the daily limit is used up. The operator tries again every 15 minutes. Check
  that every `itemPath` uses IDs, or raise `pollingInterval`.
- **`no items found`:** the item is in another vault, or its ID is wrong. A rate limit can also show up as
  this error.
- **A Secret that was deleted doesn't come back:** the hourly check only looks at existing Secrets. Use the
  `annotate` command under "Change a secret".

## Older secrets in the Git history

Until December 2026 the secrets were in Git, encrypted with SOPS. Those files are still in the history, so
keep `age.key` private.
