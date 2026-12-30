# Cluster rebuild runbook

How to rebuild the cluster from Git, 1Password and the latest etcd snapshot (spec REC-2). For the
target time, see "Recovery targets" in [spec.md](spec.md).

> **Not tried yet.** The restore drill is issue #170. The times below are estimates. Replace them
> with measured ones after the drill.

Follow the steps in order, in one shell: later steps use variables from earlier ones. Each step says
how to check whether it's already done, so you can pick up again after an interruption. Commands run
from the repo root unless the block starts with a `cd`.

| Step | What | Estimate |
|------|------|----------|
| 0 | [Gather inputs](#0-gather-inputs) | 10 min |
| 1 | [New VMs](#1-new-vms) | 20 min |
| 2 | [Talos and etcd](#2-talos-and-etcd) | 25 min |
| 3 | [1Password token](#3-1password-token) | 5 min |
| 4 | [ArgoCD](#4-argocd) | 30 min |
| 5 | [Data on the Plex node](#5-data-on-the-plex-node) | 20 min |
| 6 | [Final checks](#6-final-checks) | 10 min |

**Run Terraform by hand, not with GitHub Actions.** The **Terraform apply** workflow can't do a rebuild:
it reaches the nodes through the subnet router in the cluster, it only starts when the cluster is
healthy, and it would bootstrap an empty etcd. Until step 6 is done, don't approve a waiting run and
don't merge Talos changes.

**Lost only part of the cluster?**

- **A worker:** do step 0 without the snapshot, then step 1 and "Reinstall" under "Add or reinstall a
  node" in [talos/UPGRADE.md](../talos/UPGRADE.md). For talos-wk01, also do step 5.
- **The control plane:** do steps 0 to 2, but in 2a make Terraform forget only the control plane and
  the cluster. The workers have the same cluster secrets and rejoin by themselves. Then do step 6.

## Where the values come from

| Value | Source |
|-------|--------|
| Node names, addresses, Talos and Kubernetes versions | `terraform/talos/prod.tfvars` |
| The cluster's keys | The Terraform state of `terraform/talos/`. Backup: `talos-secrets` in 1Password |
| Where the Terraform state is | [terraform/README.md](../terraform/README.md) |
| VM sizes, hosts, disks, GPU | `terraform/proxmox/prod.tfvars` |
| NAS address and share | `kubernetes/core/nfs-csi/templates/storage.yaml` (`nfs-config`) |
| Chart versions | `Chart.yaml` of each app |
| All other secrets | [secrets.md](secrets.md) |

## 0. Gather inputs

- **A workstation on the home network** with this repo on `main`, and `terraform`, `talosctl`,
  `kubectl`, `helm`, `op` and [`yq`](https://github.com/mikefarah/yq) (the Go version). Tailscale access
  through the cluster is down during a rebuild. Use the `talosctl` version that this prints:

  ```bash
  REPO=$(git rev-parse --show-toplevel); cd "$REPO"
  VERSION=$(sed -nE 's/^ *image_version *= *"(.*)"/\1/p' terraform/talos/prod.tfvars | sort -V | tail -n 1)
  echo "$VERSION"; talosctl version --client
  ```

- **1Password.** Sign in with `op`, as someone who can read the vaults that the operator can't. If your
  usual devices are gone, use the Emergency Kit.

  ```bash
  op document get talos-secrets >/dev/null && echo "1Password OK"
  ```

- **The Terraform credentials**, for the state and for Proxmox. Set all five variables from "Set up a
  machine" in [terraform/README.md](../terraform/README.md).
- **Working Proxmox hosts, NAS, and DNS.** This runbook doesn't rebuild those.
- **The latest etcd snapshot.** A daily job stores them on the NAS, in
  `<nfs-config share>/etcd-backup/etcd-snapshots/`. Copy the newest `etcd-*.db` to a directory
  **outside the repo**, because it contains all Kubernetes secrets:

  ```bash
  mkdir -p -m 700 ~/rebuild
  # copy the newest etcd-*.db from the NAS into ~/rebuild/, then:
  SNAPSHOT=$(ls -1 ~/rebuild/etcd-*.db | sort | tail -n 1); echo "$SNAPSHOT"
  ```

  Changes in the cluster after that snapshot are lost. ArgoCD applies whatever is in Git again.

**No usable snapshot?** Follow the same steps, with the parts marked *Without a snapshot*. App config on
the NAS survives, but everything that was only in etcd is gone.

## 1. New VMs

**Talos ISO.** Print the URL of the ISO for the version in Git:

```bash
echo "https://factory.talos.dev/image/$(openssl dgst -sha256 -r talos/schematics/base.yaml | cut -d' ' -f1)/$VERSION/nocloud-amd64.iso"
```

Upload it to the Proxmox storage in `talos_iso_path` in `terraform/proxmox/prod.tfvars`, and set
`talos_iso_path` to its file name. Don't use an older ISO that is still there: an older Talos doesn't
know all settings in the machine config. All nodes can use this ISO, because step 2 installs the right
extensions per node.

**New hardware?** Change host names, storage or the GPU address in `terraform/proxmox/prod.tfvars` first.
Keep the data disk and GPU settings of talos-wk01: Plex needs both.

**Create the VMs:**

```bash
cd "$REPO/terraform/proxmox"
terraform init -backend-config=prod.backend
terraform apply -var-file=prod.tfvars
```

Read the plan before you answer `yes`: it must only create the VMs you lost.

- **A broken VM still exists:** replace it with
  `terraform apply -var-file=prod.tfvars -replace='<address from terraform state list>'`.
  This deletes its disks. For talos-wk01, that includes the Plex config: step 5 restores last night's
  copy.
- **The state is lost:** VMs with the same `vm_id` block the new ones. Check in Proxmox that they're the
  dead ones and remove them, or `terraform import` the ones you keep.

The new VMs boot from the ISO, and show their address on the Proxmox console. That must be the address
in `terraform/talos/prod.tfvars`. If it isn't, add a DHCP reservation for the VM's MAC address and
reboot it.

Commit the changes to `prod.tfvars` on a branch when the rebuild is done.

## 2. Talos and etcd

```bash
cd "$REPO/terraform/talos"
terraform init -backend-config=prod.backend
terraform state list
```

The new nodes need the **same** cluster secrets as the old ones, because the Kubernetes Secrets in the
snapshot are encrypted with one of those keys. Never run `talosctl gen secrets` in a rebuild.

- **The list shows `talos_machine_secrets.homelab`:** good, leave it alone.
- **It doesn't:** import them from 1Password:

  ```bash
  terraform import -var-file=prod.tfvars talos_machine_secrets.homelab <(op document get talos-secrets)
  ```

Then make a client config for `talosctl`:

```bash
CP=$(echo local.control_plane | terraform console -var-file=prod.tfvars | tr -d '"'); echo "$CP"
mkdir -p -m 700 "$REPO/talos/clusterconfig"
export TALOSCONFIG="$REPO/talos/clusterconfig/talosconfig"
talosctl gen config homelab "https://$CP:6443" --with-secrets <(op document get talos-secrets) \
  --output-types talosconfig --output "$TALOSCONFIG" --force
talosctl config endpoint "$CP"
```

### 2a. Install Talos

If the list still showed the old nodes, make Terraform forget them and the cluster. This only changes the
state. Keep `talos_machine_secrets`:

```bash
terraform state rm talos_machine.wk03 talos_machine.wk02 talos_machine.wk01 talos_machine.cp02 talos_cluster.homelab
```

**Don't run `terraform apply` without `-target` yet.** That also creates `talos_cluster`, which bootstraps
an empty etcd before you can restore the snapshot. Install only the nodes:

```bash
terraform apply -var-file=prod.tfvars -target=talos_machine.cp02
```

The control plane is last in the chain, so this does the workers first. The plan must only create
`talos_machine` resources. Each node installs Talos and reboots, which takes a few minutes.

*Without a snapshot:* run `terraform apply -var-file=prod.tfvars` instead, and continue with 2c.

### 2b. Restore etcd

Wait until etcd is ready. Until the control plane has rebooted, this fails to connect:

```bash
talosctl --nodes "$CP" service etcd   # STATE must be Preparing
```

Then restore the snapshot. Do this **once**:

```bash
talosctl --nodes "$CP" bootstrap --recover-from="$SNAPSHOT"
talosctl --nodes "$CP" etcd status
```

When etcd runs, let Terraform adopt the cluster. It leaves an etcd that already runs alone:

```bash
terraform apply -var-file=prod.tfvars
```

The plan must only create `talos_cluster.homelab`.

### 2c. Get access and check

```bash
talosctl --nodes "$CP" kubeconfig
kubectl get nodes
```

*Without a snapshot:* the nodes stay `NotReady`, because there is no network yet. Install the CRDs that
the apps need from each other, and then Cilium. ArgoCD takes them over in step 4.

```bash
cd "$REPO"
GATEWAY_API=$(yq .spec.source.targetRevision kubernetes/core/gateway-api/application.yaml)
kubectl apply --server-side -f "https://github.com/kubernetes-sigs/gateway-api/releases/download/$GATEWAY_API/standard-install.yaml"
for chart in kubernetes/core/cert-manager kubernetes/core/onepassword-operator kubernetes/observability/kube-prometheus-stack; do
  helm dependency update "$chart"
  helm template crds "$chart" --include-crds | yq 'select(.kind == "CustomResourceDefinition")' | kubectl apply --server-side -f -
done

helm dependency update kubernetes/core/cilium
yq .cilium kubernetes/core/cilium/values.yaml |
  helm install cilium kubernetes/core/cilium/charts/cilium-*.tgz --namespace kube-system -f -
kubectl -n kube-system rollout status daemonset/cilium --timeout=10m
```

In both cases, end with:

```bash
talosctl --nodes "$CP" health --wait-timeout 30m
```

## 3. 1Password token

The 1Password operator creates all other Secrets, but it needs its own token first. Check whether it's
there. This doesn't show the value:

```bash
kubectl -n onepassword describe secret onepassword-service-account-token
```

With the snapshot restored it is, together with all other Secrets. If it isn't, create it as described in
"Create the operator's token" in [secrets.md](secrets.md).

## 4. ArgoCD

With the snapshot restored, ArgoCD and its apps are already there. Skip to "Check".

*Without a snapshot*, install ArgoCD first:

```bash
cd "$REPO"
helm dependency update kubernetes/core/argocd
helm install argocd kubernetes/core/argocd/charts/argo-cd-*.tgz \
  --namespace argocd --create-namespace -f kubernetes/bootstrap/argocd/values.yaml
kubectl -n argocd rollout status deployment/argocd-repo-server --timeout=10m
```

Then create the core apps directly. The root app `core` would create them in waves, and get stuck: Cilium
comes first, but its certificate needs cert-manager, which comes later.

```bash
find kubernetes/core -name '*application.yaml' -exec kubectl apply -f {} \;
```

When those apps are `Healthy`, add the three root apps:

```bash
kubectl apply -f kubernetes/core/argocd-apps.yaml \
  -f kubernetes/apps/apps.yaml \
  -f kubernetes/observability/observability.yaml
```

### Check

```bash
kubectl -n argocd get applications -w   # all Synced and Healthy
```

`plex`, `gatus` and `gatus-malo` can stay unhealthy until step 5. For the others:

- **An app stopped trying** (`SyncFailed`, often because it was too early): start its sync again with
  `kubectl -n argocd patch application <name> --type merge -p '{"operation":{"sync":{}}}'`.
- **An app waits for a Secret:** see "Troubleshooting" in [secrets.md](secrets.md).

*Without a snapshot*, volumes on `nfs-config` come back with their data, because their directory on the NAS
is named after the namespace and the volume claim. Certificates are requested again, and Tailscale
devices register again, so remove the old ones in its admin console.

## 5. Data on the Plex node

**Skip this step if the data disk of talos-wk01 survived.** Plex and Gatus keep their data on that disk.

### Gatus

Its history isn't backed up, so it starts empty. With the snapshot restored, its old volumes point to
directories that are gone. Delete them, and ArgoCD creates new ones:

```bash
for app in observability/gatus gatus-malo/gatus-malo; do
  ns=${app%/*}; name=${app#*/}
  PV=$(kubectl -n "$ns" get pvc "$name" -o jsonpath='{.spec.volumeName}')
  kubectl -n "$ns" delete pvc "$name" --wait=false
  kubectl -n "$ns" delete pod -l app.kubernetes.io/instance="$name"
  kubectl delete pv "$PV"
done
```

*Without a snapshot*, skip this: the volumes are already new.

### Plex

With the snapshot restored, the old volume points to a directory that is gone, so Plex hangs in
`ContainerCreating`. *Without a snapshot*, Plex may already run on an empty volume, as a new server. In
both cases, replace the volume with the nightly copy on the NAS.

Do this before the next nightly backup, which could replace the good copy with the empty one. The first
commands below pause it.

```bash
cd "$REPO"

# Stop ArgoCD from undoing the manual steps. The root app too, or it turns plex back on.
kubectl -n argocd patch application apps --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'
kubectl -n argocd patch application plex --type merge -p '{"spec":{"syncPolicy":{"automated":null}}}'

# Stop Plex and the nightly backup.
kubectl -n media scale deployment/plex --replicas=0
kubectl -n media patch cronjob plex-config-backup -p '{"spec":{"suspend":true}}'

# The NAS copy must be Bound.
kubectl -n media get pvc plex-config-backup

# Drop the empty or dangling volume.
PV=$(kubectl -n media get pvc plex -o jsonpath='{.spec.volumeName}'); echo "$PV"
kubectl -n media delete pvc plex
kubectl delete pv "$PV"

# Restore the NAS copy onto a new local-path volume.
kubectl apply -f docs/plex-config-restore.yaml
kubectl -n media wait --for=condition=complete job/plex-config-restore --timeout=60m
kubectl -n media logs job/plex-config-restore | tail -n 20
kubectl -n media delete job plex-config-restore   # keep the PVC

# Hand Plex back to ArgoCD.
kubectl apply -f kubernetes/apps/apps.yaml
kubectl -n media patch cronjob plex-config-backup -p '{"spec":{"suspend":false}}'
kubectl -n media scale deployment/plex --replicas=1
```

`kubectl -n media get pvc plex` shows the new volume (it binds once the Job is scheduled). If
the Job fails, read its log: it refuses to run when the NAS copy has no library database or
the target is not empty.

**Check:**

```bash
kubectl -n argocd get application plex -o jsonpath='{.spec.syncPolicy.automated}{"\n"}'
kubectl -n media get pods -o wide            # plex Running on talos-wk01
kubectl -n media exec deployment/plex -- df -h /config   # a local disk, not the NAS
```

Open Plex: the libraries and watch history are there, and it is the same server, not a new
one asking to be claimed. Then run the backup once:
`kubectl -n media create job --from=cronjob/plex-config-backup plex-config-backup-after-rebuild`.

## 6. Final checks

```bash
kubectl -n argocd get applications          # all Synced and Healthy
kubectl get pods -A | grep -vE 'Running|Completed'
kubectl -n etcd-backup create job --from=cronjob/etcd-backup etcd-backup-after-rebuild
cd "$REPO/terraform/talos" && terraform plan -var-file=prod.tfvars   # no changes
```

- Check that the new etcd snapshot is on the NAS.
- Open a public app through the tunnel, and an internal one over Tailscale.
- Delete `~/rebuild/`: the snapshot contains all secrets.
- GitHub Actions works again now. If a **Terraform apply** run was waiting, you can approve it.
- Write down how long each step took, and update the estimates above.
