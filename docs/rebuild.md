# Rebuild the cluster

How to rebuild the cluster from Git, 1Password and the latest etcd snapshot (spec REC-2). The target
is under 2 hours.

> **Not tested in a real rebuild yet.** That drill is issue #170. The times are estimates until then.

| Step | Estimate |
|------|----------|
| [1. Collect what you need](#1-collect-what-you-need) | 10 min |
| [2. Create the VMs](#2-create-the-vms) | 20 min |
| [3. Install Talos and restore etcd](#3-install-talos-and-restore-etcd) | 25 min |
| [4. Check 1Password and ArgoCD](#4-check-1password-and-argocd) | 20 min |
| [5. Restore the disk of the Plex node](#5-restore-the-disk-of-the-plex-node) | 20 min |
| [6. Final checks](#6-final-checks) | 10 min |

Do the steps in order and in one shell, because later steps use variables from earlier ones. Run every
command from the root of the repo.

**Lost only one VM?**

- **A worker:** do steps 1 and 2, without the snapshot. Then follow "Set up your shell" and "Add or reinstall
  a node" in [talos/UPGRADE.md](../talos/UPGRADE.md). For talos-wk01, also do step 5.
- **The control plane:** do steps 1 to 3. In step 3, only remove `talos_machine.cp02` and
  `talos_cluster.homelab` from the state. The plan in point 4 then only creates `talos_machine.cp02`.

## 1. Collect what you need

- **A computer on the home network**, with this repo on `main`. Tailscale doesn't reach the nodes while
  the cluster is down, because its subnet router runs in the cluster. For the same reason, GitHub Actions
  can't do this work: don't approve any Terraform run until you're done.
- **The tools** `terraform`, `talosctl`, `kubectl`, `helm` and `op`. `talosctl` needs the same minor version
  as `image_version` in `terraform/talos/prod.tfvars`.
- **1Password**, signed in. Without your usual devices, use the Emergency Kit.
- **The Terraform credentials.** Set them as described under "Set up a machine" in
  [terraform/README.md](../terraform/README.md), including the Proxmox token.
- **Working Proxmox hosts, NAS and Pi-hole.** This runbook doesn't cover those.
- **The latest etcd snapshot.** They are on the NAS, in `etcd-backup/etcd-snapshots/` on the `nfs-config`
  share (`kubernetes/core/nfs-csi/templates/storage.yaml`). Copy the newest `etcd-*.db` to a directory
  outside the repo. It contains all secrets of the cluster.

  ```bash
  mkdir -p -m 700 ~/rebuild
  # Copy the snapshot to ~/rebuild first
  SNAPSHOT=$(ls ~/rebuild/etcd-*.db | tail -n 1); echo "$SNAPSHOT"
  ```

  No snapshot at all? Read [Without a snapshot](#without-a-snapshot) first.

## 2. Create the VMs

1. Download the ISO of the Talos version the nodes run. An older ISO doesn't understand the config. This
   prints the link:

   ```bash
   VERSION=$(sed -nE 's/^ *image_version *= *"(.*)"/\1/p' terraform/talos/prod.tfvars | sort -V | tail -n 1)
   SCHEMATIC=$(openssl dgst -sha256 -r talos/schematics/base.yaml | cut -d' ' -f1)
   echo "https://factory.talos.dev/image/$SCHEMATIC/$VERSION/nocloud-amd64.iso"
   ```

   One ISO is enough for all VMs: each node gets its own extensions during the install.
2. Upload it to Proxmox, and set `talos_iso_path` in `terraform/proxmox/prod.tfvars` to its name. If a
   Proxmox host changed too, update its values in the same file.
3. Create the VMs:

   ```bash
   terraform -chdir=terraform/proxmox init -backend-config=prod.backend
   terraform -chdir=terraform/proxmox apply -var-file=prod.tfvars
   ```

   The plan must only create the VMs that are gone. If a broken VM still exists, delete it in Proxmox first.
4. Check the console of each VM in Proxmox. It must show Talos in maintenance mode, on the address the node
   has in `terraform/talos/prod.tfvars`. If the address differs, add a DHCP reservation for the VM and
   reboot it.

## 3. Install Talos and restore etcd

1. Set up `terraform` and `talosctl` as described under "Set up your shell" in
   [talos/UPGRADE.md](../talos/UPGRADE.md), up to and including the client config. Go back to the root of the
   repo, and fill in the address of the control plane from `terraform/talos/prod.tfvars`:

   ```bash
   CP="<control plane address>"
   terraform -chdir=terraform/talos state list
   ```

2. The list must contain `talos_machine_secrets.homelab`: the new nodes need the old keys to read the
   snapshot. If it's missing, follow "Restore the secrets" in the same document. Never make new keys.
3. Remove the old nodes from the state. This doesn't touch the keys:

   ```bash
   terraform -chdir=terraform/talos state rm talos_machine.wk03 talos_machine.wk02 talos_machine.wk01 \
     talos_machine.cp02 talos_cluster.homelab
   ```

   Leave out the ones that aren't in the list.
4. Install Talos on all nodes. **Don't leave out `-target`**: without it, Terraform also starts an empty
   etcd, and you can't restore the snapshot any more.

   ```bash
   terraform -chdir=terraform/talos apply -var-file=prod.tfvars -target=talos_machine.cp02
   ```

   The plan must create the `talos_machine` resources you removed, and nothing else. The nodes are done one by one,
   control plane last.
5. Wait until the state of etcd is `Preparing`:

   ```bash
   talosctl --nodes $CP service etcd
   ```

6. Restore the snapshot. Do this once:

   ```bash
   talosctl --nodes $CP bootstrap --recover-from="$SNAPSHOT"
   ```

7. Let Terraform take over the cluster. The plan must only create `talos_cluster.homelab`. It sees that etcd
   already runs, and leaves it alone.

   ```bash
   terraform -chdir=terraform/talos apply -var-file=prod.tfvars
   ```

8. Get access to Kubernetes and check the cluster:

   ```bash
   talosctl --nodes $CP kubeconfig
   talosctl --nodes $CP health
   kubectl get nodes
   ```

## 4. Check 1Password and ArgoCD

The snapshot brings back everything that was in the cluster, including ArgoCD, all Secrets and the token of
the 1Password operator. ArgoCD then brings the cluster up to date with Git.

```bash
kubectl -n argocd get applications
kubectl get onepassworditem -A
```

Wait until every app is `Synced` and `Healthy`, except `plex`, `gatus` and `gatus-malo`: they wait for step 5
if talos-wk01 is new. If an item isn't ready, see "Troubleshooting" in [secrets.md](secrets.md).

## 5. Restore the disk of the Plex node

Skip this step if the data disk of talos-wk01 survived and you restored the etcd snapshot. A new disk is empty, so the apps that keep their data
on it can't start: Plex and the two Gatus instances.

**Gatus** only loses its uptime history. Remove the old volumes, and ArgoCD makes new ones:

```bash
for app in observability/gatus gatus-malo/gatus-malo; do
  ns=${app%/*} name=${app#*/}
  pv=$(kubectl -n "$ns" get pvc "$name" -o jsonpath='{.spec.volumeName}')
  kubectl -n "$ns" delete pvc "$name" --wait=false
  kubectl -n "$ns" delete pod -l app.kubernetes.io/instance="$name"
  kubectl delete pv "$pv"
done
```

**Plex** gets its config back from the nightly copy on the NAS. The backup overwrites that copy, so it stays off
until Plex works again:

1. Stop the backup, its running Jobs and Plex. ArgoCD must not undo this, so pause it for the `apps` and `plex`
   apps:

   ```bash
   kubectl -n argocd patch application apps --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
   kubectl -n argocd patch application plex --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
   kubectl -n media patch cronjob plex-config-backup -p '{"spec":{"suspend":true}}'
   kubectl -n media get jobs -o name | grep plex-config-backup | xargs kubectl -n media delete
   kubectl -n media scale deployment plex --replicas=0
   ```

2. Remove the old volume:

   ```bash
   PV=$(kubectl -n media get pvc plex -o jsonpath='{.spec.volumeName}')
   kubectl -n media delete pvc plex
   kubectl delete pv "$PV"
   ```

3. Copy the config to a new volume. The Job stops if the copy on the NAS has no Plex database, or if the new
   volume isn't empty.

   ```bash
   kubectl apply -f docs/plex-config-restore.yaml
   kubectl -n media wait --for=condition=complete job/plex-config-restore --timeout=60m
   kubectl -n media logs job/plex-config-restore --tail=20
   ```

   The log must end with `restore complete` and the sizes. If not, stop here and leave the backup off. To try
   again, delete the Job and repeat points 2 and 3.

4. Start Plex, and let ArgoCD take over again:

   ```bash
   kubectl -n media delete job plex-config-restore
   kubectl -n media scale deployment plex --replicas=1
   kubectl apply -f kubernetes/apps/apps.yaml
   ```

5. Open Plex. It must show your libraries and watch history, and not ask to be claimed. Only then turn the
   backup on again:

   ```bash
   kubectl -n media patch cronjob plex-config-backup -p '{"spec":{"suspend":false}}'
   ```

## 6. Final checks

```bash
kubectl -n argocd get applications
kubectl get pods -A | grep -vE 'Running|Completed'
kubectl -n etcd-backup create job --from=cronjob/etcd-backup etcd-backup-after-rebuild
```

- Every app is `Synced` and `Healthy`, and the new etcd snapshot is on the NAS.
- One public and one internal app open in the browser.
- `terraform plan -var-file=prod.tfvars` shows no changes, in both `terraform/talos` and `terraform/proxmox`.
- Open a PR for the changes in `terraform/proxmox/prod.tfvars`.
- Delete `~/rebuild`.
- Put the real times in the table at the top.

## Without a snapshot

You then start with an empty cluster, and ArgoCD deploys everything again. The app config on the NAS is still
there and gets used again. What was only in the cluster is lost.

Do steps 1 and 2, and these instead of steps 3 and 4:

1. Do points 1 to 4 of step 3, but without `-target`. Terraform then also starts an empty etcd. Then run
   `talosctl --nodes $CP kubeconfig`.
2. Install Cilium. The nodes stay `NotReady` until it runs.

   ```bash
   helm repo add cilium https://helm.cilium.io
   helm dependency build kubernetes/core/cilium
   helm template cilium kubernetes/core/cilium --namespace kube-system \
     --set cilium.prometheus.serviceMonitor.enabled=false \
     --set cilium.operator.prometheus.serviceMonitor.enabled=false \
     --set cilium.hubble.metrics.serviceMonitor.enabled=false \
     --show-only 'charts/cilium/templates/*.yaml' \
     --show-only 'charts/cilium/templates/*/*.yaml' \
     --show-only 'charts/cilium/templates/*/*/*.yaml' \
     | kubectl apply --server-side --field-manager=argocd-controller -f -
   kubectl wait node --all --for=condition=Ready --timeout=10m
   ```

3. Create the token of the 1Password operator, as described in [secrets.md](secrets.md).
4. Install ArgoCD:

   ```bash
   kubectl apply -f kubernetes/bootstrap/argocd/namespace.yaml
   helm repo add argo https://argoproj.github.io/argo-helm
   helm dependency build kubernetes/core/argocd
   helm install argocd kubernetes/core/argocd/charts/argo-cd-*.tgz \
     --namespace argocd -f kubernetes/bootstrap/argocd/values.yaml --wait --timeout 10m
   ```

5. Take a snapshot of the `nfs-config` dataset on the NAS. It keeps the good copy of the Plex config safe, because
   Plex starts empty in the next point.
6. Deploy the apps in this order. Cilium and cert-manager use resource types that other apps install, so on an
   empty cluster those apps go first. Cilium only looks for the Gateway API when it starts, so it needs a
   restart:

   ```bash
   kubectl apply -f kubernetes/core/gateway-api/application.yaml \
     -f kubernetes/core/onepassword-operator/application.yaml
   kubectl -n argocd wait application gateway-api onepassword-operator \
     --for=jsonpath='{.status.health.status}'=Healthy --timeout=10m
   kubectl -n kube-system rollout restart deployment cilium-operator

   kubectl apply -f kubernetes/observability/observability.yaml
   kubectl wait --for=create crd/servicemonitors.monitoring.coreos.com --timeout=15m

   kubectl apply -f kubernetes/core/cert-manager/application.yaml
   kubectl -n argocd wait application cert-manager \
     --for=jsonpath='{.status.health.status}'=Healthy --timeout=10m

   kubectl apply -f kubernetes/core/argocd-apps.yaml -f kubernetes/apps/apps.yaml
   ```

7. Turn off the Plex backup right away, so it doesn't overwrite the copy on the NAS:

   ```bash
   kubectl -n media wait --for=create cronjob/plex-config-backup --timeout=30m
   kubectl -n media patch cronjob plex-config-backup -p '{"spec":{"suspend":true}}'
   ```

8. If an app stays `OutOfSync` because its sync failed, sync it again in ArgoCD.
9. In the Tailscale admin console, remove the old devices of the cluster and approve the routes of the new
   ones.

Then do the Plex part of step 5, also if the disk of talos-wk01 survived: Plex got a new, empty volume. If the
backup did run in between, first restore its directory from the NAS snapshot. Finish with step 6.
