# Terraform

| Directory | Manages |
|-----------|---------|
| `proxmox/` | The VMs on Proxmox |
| `talos/` | Talos config, and Talos and Kubernetes versions. See [talos/UPGRADE.md](../talos/UPGRADE.md) |

## State

Each directory keeps its state in its own file in one S3-compatible bucket outside the homelab. So
it survives the loss of the workstation and the homelab, and Terraform works while the cluster is down.

**The state of `talos/` holds the cluster's keys and tokens.** Anyone who can read the bucket controls
the cluster.

The bucket's details stay out of this public repo. They go in a git-ignored `*.s3.tfbackend` file per
directory, next to a committed `.example`.

### The bucket

Create it by hand, because Terraform needs it before it can run. It must have:

- No public access, and encryption at rest.
- Versioning, so an earlier state can be restored. Add a lifecycle rule that removes old versions
  after a while.
- Support for conditional writes (`If-None-Match`). The state lock depends on it.
- An access key for this bucket only, which can list the bucket and read, write and delete objects.

### Set up a machine

Do this once per directory, here with `talos` as the example:

```bash
cd terraform/talos
cp talos.s3.tfbackend.example talos.s3.tfbackend   # then fill it in
export AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=...
terraform init -backend-config=talos.s3.tfbackend
```

The keys must be set for every Terraform command. Take them from your password manager, and don't put
them in the `.s3.tfbackend` file: Terraform copies its contents into `.terraform/`.

To check that locking works, run `terraform plan` in two shells at the same time. One must fail
with `Error acquiring the state lock`.

### Move an existing local state

`proxmox/` has a local state on the workstation. Move it once, from that workstation:

1. Copy `terraform.tfstate` to a safe place outside the repo.
2. Fill in `proxmox.s3.tfbackend` and set the keys, as above.
3. Move the state, and answer `yes` to the question:

   ```bash
   cd terraform/proxmox
   terraform init -backend-config=proxmox.s3.tfbackend -migrate-state
   terraform plan
   ```

   The plan must show no changes. If it wants to create the VMs, stop: the state didn't move.
4. Repeat the plan from a fresh clone, with the same `terraform.tfvars`.
5. Delete the local `terraform.tfstate`, its `.backup` and the copy from step 1.

`talos/` has no state yet. Its first run is described in [talos/UPGRADE.md](../talos/UPGRADE.md).

### Restore an earlier state

Restore the earlier version of the object in the bucket, then run `terraform plan` and check that it
shows what you expect before you apply anything.

## Check without the state

These need no bucket, keys or access to the homelab:

```bash
terraform fmt -check
terraform init -backend=false
terraform validate
```
