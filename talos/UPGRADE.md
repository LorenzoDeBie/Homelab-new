# Talos config and upgrades

How to change the Talos machine config, and how to upgrade Talos and Kubernetes. Terraform does
both, from `terraform/talos/`.

## How it fits together

| File | Holds |
|------|-------|
| `terraform/talos/cluster.tf` | Versions, nodes, addresses. The file you edit most |
| `terraform/talos/config.tf` | Builds the machine config per node from the patches |
| `terraform/talos/main.tf` | One `talos_machine` per node, in upgrade order, and the `talos_cluster` |
| `terraform/talos/secrets.tf` | Reads the cluster secrets |
| `talos/patches/` | Machine config settings: `all.yaml`, `controlplane.yaml`, and extras per node |
| `talos/schematics/` | System extensions per kind of node |
| `talos/talsecret.sops.yaml` | The cluster's keys and tokens, encrypted with SOPS |

Things to know:

- **Secrets stay out of the state and out of saved plans.** Terraform decrypts them in memory and
  passes them through write-only arguments.
- **A plan doesn't contact the nodes.** It compares the code with what Terraform applied last, so
  it doesn't notice a change made with `talosctl`. Make changes here instead.
- **A plan shows that a node's config changes, not what changes.** It only shows a hash. Review the
  diff of the PR for the details.
- **Applying a config change can reboot a node.** Talos decides whether the change needs it.
- ArgoCD doesn't manage any of this. Merging a change does nothing until you apply it.

## Set up your shell

You need `terraform`, `talosctl` and `kubectl`, and the age key:

```bash
export SOPS_AGE_KEY_FILE=$PWD/age.key   # from the repo root
cd terraform/talos
terraform init
```

The checks below also use `talosctl`, which needs a client config. To make one, from the repo root:

```bash
mkdir -p -m 700 talos/clusterconfig
sops exec-file talos/talsecret.sops.yaml 'talosctl gen config homelab https://<control plane address>:6443 \
  --with-secrets {} --output-types talosconfig --output talos/clusterconfig/talosconfig --force'
export TALOSCONFIG=$PWD/talos/clusterconfig/talosconfig
talosctl config endpoint <control plane address>
```

That file gives full access to the cluster. The directory is git-ignored; never commit it.

The commands below use these addresses:

```bash
ip() { kubectl get nodes "$@" -o jsonpath='{.items[*].status.addresses[?(@.type=="InternalIP")].address}' | tr ' ' ,; }
CP=$(ip -l node-role.kubernetes.io/control-plane)
NODES=$(ip)
```

## First run

The cluster existed before this Terraform code, so the first apply adopts it. Creating a
`talos_machine` for a running node applies its config, and only upgrades it if its version or
schematic differs from `cluster.tf`. Creating the `talos_cluster` skips the bootstrap when etcd
already runs.

1. Check that `cluster.tf` has the versions the cluster runs now:

   ```bash
   kubectl get nodes -o wide
   talosctl --nodes $NODES get extensions
   ```

2. Take an etcd snapshot, as described under "Upgrade Talos".
3. Adopt one node, check that it's healthy, then do the rest:

   ```bash
   terraform apply -target=talos_machine.wk03
   talosctl --nodes $CP health
   terraform apply
   ```

The state is a local file. If you lose it, repeat these steps.

## Change the config

1. Edit the patches or `cluster.tf` on a branch, run the checks from `AGENTS.md` and open a PR.
2. After the merge, run `terraform plan`, then `terraform apply`. It changes the nodes one by one.

Don't combine a config change with a new Kubernetes version. The new version would then reach the
nodes through their config, without the checks that a Kubernetes upgrade does.

## Upgrade Talos

Upgrade to the latest patch of the current minor, then of the next minor, and so on. Never skip a
minor: Talos only tests upgrades between adjacent ones.

Check first:

- The [Talos release notes](https://github.com/siderolabs/talos/releases) of the target version.
- The [support matrix](https://docs.siderolabs.com/talos/latest/getting-started/support-matrix).
  The new Talos must support the Kubernetes version the cluster runs now.
- That the Terraform provider supports the new Talos. Its
  [release notes](https://github.com/siderolabs/terraform-provider-talos/releases) name the Talos
  version it's built with.

For each step:

1. Set `talos_version` in `cluster.tf` on a branch. Leave `config_format` alone. Bump
   `talosctlImage` and `etcdutlImage` in `kubernetes/core/etcd-backup/values.yaml` in the same PR,
   to match the new Talos and the etcd version it ships. Merge it.
2. Check that the cluster is healthy, and take an etcd snapshot outside the repo. The snapshot
   contains all Kubernetes secrets, so delete it when you're done.

   ```bash
   talosctl --nodes $CP health
   talosctl --nodes $CP etcd snapshot ~/etcd-before-upgrade.db
   ```

3. Upgrade the first node, and check it:

   ```bash
   terraform apply -target=talos_machine.wk03
   talosctl --nodes $CP health
   kubectl get nodes -o wide
   ```

4. Upgrade the rest with `terraform apply`. For each node it installs the new image, drains the
   node, reboots it, waits until it's ready and uncordons it. Then it starts on the next one. A
   failure stops the rest.

   **While the nodes still run a Talos older than v1.13**, Terraform doesn't drain them and only
   waits for the reboot, not until the node is ready. Repeat step 3 for each node instead, in the
   order of `main.tf`.

   Plex is down while its node reboots, and the Kubernetes API while the control plane does. Apps
   keep running then.
5. Check that every node kept its extensions, and that the Plex node still offers its GPU:

   ```bash
   talosctl --nodes $NODES get extensions
   kubectl get nodes -o custom-columns='NAME:.metadata.name,GPU:.status.allocatable.gpu\.intel\.com/i915'
   ```

   Compare the extensions with `talos/schematics/`. The node with the `gpu` schematic must show a
   GPU count.

The images come from the Image Factory, one per schematic. Never use the plain
`ghcr.io/siderolabs/installer` image: it has no extensions, so Plex would lose the GPU.

## Upgrade Kubernetes

Upgrade one minor at a time, and only to versions the running Talos supports. Take a new etcd
snapshot first, as above.

1. Preview the upgrade. This also warns about removed APIs that are still in use:

   ```bash
   talosctl --nodes $CP upgrade-k8s --to <version> --dry-run
   ```

2. Set `kubernetes_version` in `cluster.tf` on a branch, with no other changes, and merge it.
3. Run `terraform plan`. Only `talos_cluster` may change. Then run `terraform apply`. It upgrades
   the control plane first, then the kubelet on each node. The nodes don't reboot.
4. Check the result:

   ```bash
   talosctl --nodes $CP health
   kubectl get nodes -o wide
   kubectl get pods -A | grep -vE 'Running|Completed'
   kubectl -n argocd get applications
   ```

   Also open one internal and one public app, because Cilium provides the ingress.

## When an apply fails

- **Check the node before you retry.** Terraform doesn't know how far it got, so another
  `terraform apply` upgrades that node again, with another reboot, even if it had already finished.
- **The node can stay cordoned** after a failed drain. `kubectl get nodes` then shows
  `SchedulingDisabled`. Run `kubectl uncordon <node>`.
- **The node doesn't come back:** open its console in Proxmox.
- **Go back to the previous Talos:** `talosctl --nodes <node address> rollback`. On the control
  plane this can fail if the upgrade also moved etcd to a new minor. Restore the etcd snapshot in
  that case. Revert `talos_version` in Git too, before you run Terraform again.
- **Kubernetes:** don't go back a minor. Fix the problem on the new version, or restore the etcd
  snapshot.
- **Terraform itself is the problem:** `talosctl upgrade` with the image from `terraform plan`, and
  `talosctl upgrade-k8s`, do the same work. Update `cluster.tf` to match afterwards.

## Add or reinstall a node

Boot the VM from the Talos ISO. It must be reachable on the address it has in `cluster.tf`, for
example through a DHCP reservation.

- **New node:** add it to `nodes` in `cluster.tf` and add a `talos_machine` block to the chain in
  `main.tf`, before the control plane.
- **Reinstall:** run `terraform apply -replace=talos_machine.<name> -target=talos_machine.<name>`.

Deleting a node's block only removes it from the state. Terraform never resets a node.

## Change a node's extensions

A schematic's ID is the SHA-256 of its file, so formatting counts: keep the layout of the
existing files, without comments. After you change or add one, register it with the Image
Factory and check that the ID it returns matches:

```bash
curl -X POST --data-binary @talos/schematics/<name>.yaml https://factory.talos.dev/schematics
openssl dgst -sha256 -r talos/schematics/<name>.yaml
```

The next `terraform apply` installs the new image and reboots the nodes that use it, also when the
version stays the same.

## Config format

`config_format` in `cluster.tf` sets which generation of the machine config Terraform writes. Newer
Talos versions still accept older formats, so it stays put during an upgrade. From v1.14 on, the
format moves many settings into documents of their own, and the current patches no longer fit.
Raise it in a separate PR, together with the patches.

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
