# Terraform

| Directory | Manages |
|-----------|---------|
| `proxmox/` | The VMs on Proxmox |
| `talos/` | Talos config, and Talos and Kubernetes versions. See [talos/UPGRADE.md](../talos/UPGRADE.md) |

## State

Each directory keeps its state in its own file in one Cloudflare R2 bucket. So it survives the loss of
the workstation and the homelab, and Terraform works while the cluster is down.

**The state of `talos/` holds the cluster's keys and tokens.** Anyone who can read the bucket controls
the cluster.

Each directory has a `prod.backend` file with the bucket's settings. This repo is public, so the access
keys and the R2 endpoint, which contains the Cloudflare account ID, come from environment variables.

### The bucket

Create it by hand, because Terraform needs it before it can run:

- Keep public access off: no `r2.dev` URL and no custom domain. R2 encrypts everything at rest.
- Create an R2 API token with **Object Read & Write**, limited to this bucket. It gives you the access
  key ID and the secret access key. Keep both in your password manager, together with the endpoint:
  `https://<account ID>.r2.cloudflarestorage.com`.

### Set up a machine

Do this once per directory, here with `talos` as the example:

```bash
cd terraform/talos
export AWS_ENDPOINT_URL_S3=... AWS_ACCESS_KEY_ID=... AWS_SECRET_ACCESS_KEY=...
terraform init -backend-config=prod.backend
```

The three variables must be set for every Terraform command. Without the endpoint, Terraform looks for
the bucket at AWS and fails.

`proxmox/` also needs a Proxmox API token, in `PM_API_TOKEN_ID` and `PM_API_TOKEN_SECRET`.

Pass the settings to every `plan`, `apply` and `import` with `-var-file=prod.tfvars`. Terraform doesn't
load that file by itself.

### Move an existing local state

Do this once, on the machine that has the local state:

1. Copy `terraform.tfstate` to a safe place outside the repo.
2. Set the environment variables, as above.
3. Move the state, and answer `yes` to the question:

   ```bash
   terraform init -backend-config=prod.backend -migrate-state
   terraform plan -var-file=prod.tfvars
   ```

   The plan must show no changes. If it wants to create everything, stop: the state didn't move.
4. Repeat the plan from a fresh clone.
5. Delete the local `terraform.tfstate`, its backups and the copy from step 1.

### If the state is lost or damaged

R2 doesn't keep earlier versions of a file, so there is no older state to go back to. Before you change
the state by hand, save a copy outside the repo with `terraform state pull`, and delete it afterwards.
Without a copy, rebuild the state:

- `talos/`: follow "First run" in [talos/UPGRADE.md](../talos/UPGRADE.md).
- `proxmox/`: import each VM with `terraform import`, until the plan shows no changes.

## Pull requests

- **Terraform check** runs `fmt` and `validate` on every PR, without secrets.
- **Terraform plan** runs when a PR changes the Talos config, and posts the plan as a comment. It waits
  until you approve it. **Read the changes before you approve**, also those in `.github/`: everything in
  that run can read the state, and so the cluster's keys. Each new commit needs a new approval.

The secrets for the plan are in the GitHub environment `plan`, which only PRs can use after an approval.
Never store them as repository secrets: those don't need one. The key for the state is read-only.

There is no plan for `proxmox/` yet, because it has to reach Proxmox. Applying is done by hand.

## Check without the state

These need no bucket, keys or access to the homelab:

```bash
terraform fmt -check
terraform init -backend=false
terraform validate
```
