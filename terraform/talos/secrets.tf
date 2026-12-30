# The cluster's keys and tokens. They are kept in the Terraform state, so whoever can
# read the state controls the cluster. The 1Password document talos-secrets is the
# backup, and what they are imported from. See talos/UPGRADE.md.
#
# talos_version is left out on purpose: lowering it would replace the secrets.
resource "talos_machine_secrets" "homelab" {
  lifecycle {
    prevent_destroy = true
  }
}

# Used to drain a node before an upgrade. Made from the secrets on each run and not stored.
ephemeral "talos_cluster_kubeconfig" "admin" {
  cluster_name    = var.cluster_name
  machine_secrets = talos_machine_secrets.homelab.machine_secrets
  endpoint        = local.cluster_endpoint
}
