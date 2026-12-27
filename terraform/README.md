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

## GitHub Actions

| Workflow | When | Needs an approval |
|----------|------|-------------------|
| **Terraform check** | Every PR: `fmt` and `validate` | No, it has no secrets |
| **Terraform plan** | A PR that changes the Talos config: posts the plan as a comment | Yes, for each new commit |
| **Terraform apply** | A merge to `main` that changes the Talos config: applies it | Yes |

**Read the changes before you approve**, also those in `.github/`. Everything in an approved run can read
the state, and so the cluster's keys, and can reach the nodes.

- **Secrets** are in the GitHub environments `plan` (only for PRs, with a read-only key for the state) and
  `prod` (only for `main`). Never store them as repository secrets: those don't need an approval.
- **Network:** a run joins the tailnet as `tag:github-actions`. The tailnet policy lets that tag reach the
  Talos and Kubernetes APIs only. Tailscale trusts GitHub's own identity for the two environments, so no
  Tailscale key is stored.
- **`proxmox/`** isn't in here yet: plan and apply it by hand.

## Check without the state

These need no bucket, keys or access to the homelab:

```bash
terraform fmt -check
terraform init -backend=false
terraform validate
```
