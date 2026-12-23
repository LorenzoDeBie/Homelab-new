# Talos config and upgrades

How to change the Talos machine config, and how to upgrade Talos and Kubernetes. Run everything
from the `talos/` directory.

## How the config is built

`./render.sh` runs `talosctl gen config` once per node and applies the patches on top.

| File | Holds |
|------|-------|
| `cluster.env` | Cluster name, endpoint, Talos and Kubernetes versions, config format |
| `nodes.conf` | One line per node: role, address and schematic, in upgrade order |
| `schematics/` | System extensions per kind of node |
| `patches/all.yaml` | Settings for every node |
| `patches/controlplane.yaml` | Settings for control plane nodes |
| `patches/nodes/` | Hostname, address and other per-node settings |
| `talsecret.sops.yaml` | The cluster's keys and tokens, encrypted with SOPS |

The rendered files in `clusterconfig/` contain every cluster secret in plain text. That directory
is git-ignored. Never commit these files, and don't paste them or a diff of them anywhere.
Rendering needs the age key; `./render.sh check` doesn't.

## Set up your shell

Every command below uses these:

```bash
cd talos
./render.sh
export TALOSCONFIG=$PWD/clusterconfig/talosconfig
CP=$(awk '$2 == "controlplane" {print $3; exit}' nodes.conf)
NODES=$(awk '!/^#/ && NF {print $3}' nodes.conf | paste -sd, -)
```

Use a `talosctl` of the same minor version as the cluster is moving to.

## Change the config

1. Edit the patches on a branch, run `./render.sh check` and open a PR.
2. After the merge, run `./render.sh` and preview the change on one node:

   ```bash
   NAME=<node name>
   IP=$(awk -v n="$NAME" '$1 == n {print $3}' nodes.conf)
   talosctl --nodes $IP apply-config --file clusterconfig/homelab-$NAME.yaml --dry-run
   ```

   The preview also shows any setting on the node that differs from Git.
3. Run it again without `--dry-run`, check the node's health, then do the next node.

ArgoCD doesn't manage any of this. Merging a change here does nothing until you apply it.

## Upgrade Talos

Upgrade to the latest patch of the current minor, then of the next minor, and so on. Never skip a
minor: Talos only tests upgrades between adjacent ones. Renovate's PR names the newest release,
which can be several steps away.

Check first:

- The [Talos release notes](https://github.com/siderolabs/talos/releases) of the target version.
- The [support matrix](https://docs.siderolabs.com/talos/latest/getting-started/support-matrix).
  The new Talos must support the Kubernetes version the cluster runs now.

For each step:

1. Set `TALOS_VERSION` in `cluster.env` on a branch. Leave `CONFIG_FORMAT` alone. Bump
   `talosctlImage` and `etcdutlImage` in `kubernetes/core/etcd-backup/values.yaml` in the same PR,
   to match the new Talos and the etcd version it ships.
2. Check that the cluster is healthy, and take an etcd snapshot outside the repo. The snapshot
   contains all Kubernetes secrets, so delete it when you're done.

   ```bash
   talosctl --nodes $CP health
   talosctl --nodes $CP etcd snapshot ~/etcd-before-upgrade.db
   ```

3. Print the upgrade commands:

   ```bash
   ./render.sh upgrade-commands
   ```

   Each one uses the Image Factory image for that node's schematic. Never use the plain
   `ghcr.io/siderolabs/installer` image: it has no extensions, so Plex would lose the GPU.
4. Run them **one node at a time**, from top to bottom. After each node:

   ```bash
   talosctl --nodes $CP health
   kubectl get nodes -o wide
   ```

   Continue only when all nodes are `Ready` on the expected version. Plex is down while its node
   reboots, and the Kubernetes API while the control plane does. Apps keep running then.
5. Check that every node kept its extensions, and that the Plex node still offers its GPU:

   ```bash
   talosctl --nodes $NODES get extensions
   kubectl get nodes -o custom-columns='NAME:.metadata.name,GPU:.status.allocatable.gpu\.intel\.com/i915'
   ```

   Compare the extensions with `schematics/`. The node with the `gpu` schematic must show a GPU
   count.
6. Merge the PR, so Git matches the nodes again.

## Upgrade Kubernetes

Upgrade one minor at a time, and only to versions the running Talos supports. Take a new etcd
snapshot first, as above.

1. Set `KUBERNETES_VERSION` in `cluster.env` on a branch.
2. Preview the upgrade. This also warns about removed APIs that are still in use:

   ```bash
   source ./cluster.env
   talosctl --nodes $CP upgrade-k8s --to ${KUBERNETES_VERSION#v} --dry-run
   ```

3. Run it without `--dry-run`. It upgrades the control plane first, then the kubelet on each
   node, and updates the machine config on the nodes itself. The nodes don't reboot.
4. Check the result:

   ```bash
   talosctl --nodes $CP health
   kubectl get nodes -o wide
   kubectl get pods -A | grep -vE 'Running|Completed'
   kubectl -n argocd get applications
   ```

   Also open one internal and one public app, because Cilium provides the ingress.
5. Merge the PR.

## Roll back

- **Talos:** `talosctl --nodes <node address> rollback` boots the previous version. On the control
  plane this can fail if the upgrade also moved etcd to a new minor. Restore the etcd snapshot in
  that case.
- **Kubernetes:** don't go back a minor. Fix the problem on the new version, or restore the etcd
  snapshot.

If a node doesn't come back, open its console in Proxmox.

## Change a node's extensions

A schematic's ID is the SHA-256 of its file, so formatting counts: keep the layout of the
existing files, without comments. After you change or add one, register it with the Image
Factory and check that the ID it returns matches:

```bash
curl -X POST --data-binary @schematics/<name>.yaml https://factory.talos.dev/schematics
openssl dgst -sha256 -r schematics/<name>.yaml
```

The extensions change when you run the node's upgrade command, also when the version stays the same.

## Config format

`CONFIG_FORMAT` sets which generation of the machine config `talosctl` writes. Newer Talos versions
still accept older formats, so it stays put during an upgrade. From v1.14 on, the format moves many
settings into documents of their own, and the current patches no longer fit. Raise it in a separate
PR, together with the patches.

## Kubelet serving certificates

Each kubelet asks the cluster to sign its serving certificate, and nothing approves those requests
automatically. A certificate lasts a year. Without a valid one, `kubectl logs`, `kubectl exec` and
metrics fail for that node.

Check when they expire:

```bash
for ip in ${NODES//,/ }; do
  echo "$ip $(echo | openssl s_client -connect $ip:10250 2>/dev/null | openssl x509 -noout -enddate)"
done
```

A node with a missing or expiring certificate makes a new request about every 15 minutes, and
only waits for the latest one. Approve one that is a few minutes old at most:

```bash
kubectl get csr --field-selector spec.signerName=kubernetes.io/kubelet-serving \
  --sort-by=.metadata.creationTimestamp
kubectl describe csr <name>
kubectl certificate approve <name>
```

Approve it only if the requesting user is `system:node:<node>`, and the names and address in it
belong to that node.
