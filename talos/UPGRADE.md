# Talos config and upgrades

How to change the Talos machine config, and how to upgrade Talos and Kubernetes. Terraform does
both, from `terraform/talos/`.

## How it fits together

| File | Holds |
|------|-------|
| `terraform/talos/prod.tfvars` | Versions, nodes, addresses. The file you edit most |
| `terraform/talos/config.tf` | Builds the machine config per node from the patches |
| `terraform/talos/main.tf` | One `talos_machine` per node, in upgrade order, and the `talos_cluster` |
| `terraform/talos/variables.tf` | What each value in `prod.tfvars` means |
| `terraform/talos/secrets.tf` | The cluster's keys and tokens, kept in the state |
| `talos/patches/` | Machine config settings: `all.yaml`, `controlplane.yaml`, and extras per node |
| `talos/schematics/` | System extensions per kind of node |
| `talos/talsecret.sops.yaml` | Backup of those keys and tokens, encrypted with SOPS |

Things to know:

- **Add `-var-file=prod.tfvars` to every `plan`, `apply` and `import`.** Terraform doesn't load that file by
  itself. If you forget it, Terraform asks for the values: stop, and add it.
- **The state holds the cluster's keys and tokens, and so does a saved plan file.** Anyone who can
  read either controls the cluster. Don't share or upload them. The normal output of `plan` and
  `apply` hides the secrets.
- **If a plan wants to create `talos_machine_secrets`, stop.** Terraform would make new keys, which
  the cluster doesn't accept. The state is missing: see "Restore the secrets".
- **A plan reads the nodes first**, so it notices when someone changed the Talos version or the config
  with `talosctl`. It has two blind spots:
  - If it can't reach a node, it only warns (`could not refresh talos_machine`) and uses the last known
    values. Don't trust that plan.
  - It doesn't notice a Kubernetes version that was changed outside Terraform.
- **A plan shows that a node's config changes, not what changes.** It only shows a hash. Review the
  diff of the PR for the details.
- **Applying a config change can reboot a node.** Talos decides whether the change needs it.
- ArgoCD doesn't manage any of this. A merged change waits until you approve the apply.

## Set up your shell

You need `terraform`, `talosctl` and `kubectl`:

```bash
cd terraform/talos
terraform init -backend-config=prod.backend
```

That file and the credentials for the state are described in [terraform/README.md](../terraform/README.md).

The checks below also use `talosctl`, which needs a client config. To make one, you also need `sops`
and the age key. From the repo root:

```bash
export SOPS_AGE_KEY_FILE=$PWD/age.key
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
schematic differs from `prod.tfvars`. Creating the `talos_cluster` skips the bootstrap when etcd
already runs.

Set up the remote state first, as described in [terraform/README.md](../terraform/README.md). With a
local state, the secrets would sit in a plain-text file in your checkout.

1. Import the cluster's secrets, as described under "Restore the secrets".
2. Check that `prod.tfvars` has the versions the cluster runs now:

   ```bash
   kubectl get nodes -o wide
   talosctl --nodes $NODES get extensions
   ```

3. Take an etcd snapshot, as described under "Upgrade Talos".
4. Run `terraform plan -var-file=prod.tfvars`. It must show `5 to add, 0 to change, 0 to destroy`: the
   four nodes and the cluster. They can't be imported, so adopting them shows up as creating them.
5. Adopt one node, check that it's healthy, then do the rest:

   ```bash
   terraform apply -var-file=prod.tfvars -target=talos_machine.wk03
   talosctl --nodes $CP health
   terraform apply -var-file=prod.tfvars
   ```

6. Run the plan again. From now on it's empty until the code changes.

If you ever lose the state, repeat these steps.

## Restore the secrets

This puts the existing keys and tokens from the encrypted backup into the state. It doesn't contact
the cluster. From `terraform/talos/`, with `SOPS_AGE_KEY_FILE` set:

```bash
sops exec-file ../../talos/talsecret.sops.yaml 'terraform import -var-file=prod.tfvars talos_machine_secrets.homelab {}'
terraform plan -var-file=prod.tfvars
```

The plan must not create, change or replace `talos_machine_secrets`.

## Apply with GitHub Actions

This is the normal way to change or upgrade the cluster:

1. Open a PR. Approve its plan, and check the plan in the comment.
2. Merge it. The workflow **Terraform apply** starts, and waits for your approval.
3. Approve it. It checks that the cluster is healthy, then does the nodes one at a time and Kubernetes
   last, and checks the cluster again. If a node fails, it doesn't start on the next one.

If it stops, look at "When an apply fails" first. Then use **Re-run failed jobs**: finished nodes are
skipped. It won't start while the cluster is unhealthy, and a node that stayed cordoned counts as that.

It reaches the nodes through the subnet router in the cluster. That runs on every node and isn't
drained, so the connection survives a drain. A reboot can break it. The workflow makes the runner notice
that quickly, so that the provider reconnects. Don't start an apply while Renovate merges updates (the
schedule is in `renovate.json5`): a Tailscale update restarts the router. If the subnet router is down, do
it by hand on the LAN, with the commands below.

## Change the config

1. Edit the patches or `prod.tfvars` on a branch, run the checks from `AGENTS.md` and open a PR.
2. Approve the plan on the PR, and check its comment.
3. Merge it, and approve the apply. It changes the nodes one by one.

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

1. Set the `image_version` of every node in `prod.tfvars` on a branch. In the same PR, bump
   `talosctlImage` and `etcdutlImage` in `kubernetes/core/etcd-backup/values.yaml`, to match the new
   Talos and the etcd version it ships. For `talos_version`, see "Config version".
2. Check that the cluster is healthy, and take an etcd snapshot outside the repo. The snapshot
   contains all Kubernetes secrets, so delete it when you're done.

   ```bash
   talosctl --nodes $CP health
   talosctl --nodes $CP etcd snapshot ~/etcd-before-upgrade.db
   ```

3. Merge the PR and approve the apply. For each node it installs the new image, drains the node and
   reboots it. It starts on the next node when this one is ready again.

   Plex is down while its node reboots, and the Kubernetes API while the control plane does. Apps
   keep running then.

   By hand, do one node at a time, in the order of `main.tf`:

   ```bash
   terraform apply -var-file=prod.tfvars -target=talos_machine.wk03
   talosctl --nodes $CP health
   kubectl get nodes -o wide
   ```

4. Check that every node kept its extensions, and that the Plex node still offers its GPU:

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

2. Set `kubernetes_version` in `prod.tfvars` on a branch, with no other changes. In the plan, only
   `talos_cluster` may change.
3. Merge the PR and approve the apply. It upgrades the control plane first, then the kubelet on each
   node. The nodes don't reboot.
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
  that case. Revert the node's `image_version` in Git too, before you run Terraform again.
- **Kubernetes:** don't go back a minor. Fix the problem on the new version, or restore the etcd
  snapshot.
- **Terraform itself is the problem:** `talosctl upgrade` with the image from `terraform plan`, and
  `talosctl upgrade-k8s`, do the same work. Update `prod.tfvars` to match afterwards.

## Add or reinstall a node

Boot the VM from the Talos ISO. It must be reachable on the address it has in `prod.tfvars`, for
example through a DHCP reservation.

- **New node:** add it to `nodes` in `prod.tfvars` and add a `talos_machine` block to the chain in
  `main.tf`, before the control plane.
- **Reinstall:** run
  `terraform apply -var-file=prod.tfvars -replace=talos_machine.<name> -target=talos_machine.<name>`.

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

## Config version

`talos_version` in `prod.tfvars` is the version of the machine config that Terraform writes, not the
version the nodes run. It must never be newer than the nodes: an older Talos doesn't know the new
settings. Newer Talos versions still accept older configs.

- If the new version gives the same config, raise it in the PR that upgrades the nodes.
- If the config changes, raise it in its own PR after the upgrade, together with the patches. That is
  the case for v1.14: it moves many settings into documents of their own, and the current patches no
  longer fit.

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
