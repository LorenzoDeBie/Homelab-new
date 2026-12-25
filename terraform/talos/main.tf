# The nodes, in upgrade order. Each one waits for the one above it, so a change that
# touches every node reaches them one by one, control plane last. A failure stops the
# rest.
#
# Each node needs its own block: Terraform has no ordering between the instances of a
# single for_each. With -parallelism=1 they would go one by one, but in any order, and
# a failed node wouldn't stop the next one.
#
# client_configuration is the login for the nodes. It must not be the write-only
# variant: a plan would then skip reading the nodes, without saying so.
#
# Deleting a talos_machine only removes it from the state. The node itself is not reset.

resource "talos_machine" "wk03" {
  node                            = var.nodes["talos-wk03"].address
  image                           = local.images["talos-wk03"]
  machine_configuration_wo        = ephemeral.talos_machine_configuration.node["talos-wk03"].machine_configuration
  client_configuration            = talos_machine_secrets.homelab.client_configuration
  kubeconfig_wo                   = ephemeral.talos_cluster_kubeconfig.admin.kubeconfig_raw
  ignore_kubernetes_upgrade_drift = true
}

resource "talos_machine" "wk02" {
  depends_on = [talos_machine.wk03]

  node                            = var.nodes["talos-wk02"].address
  image                           = local.images["talos-wk02"]
  machine_configuration_wo        = ephemeral.talos_machine_configuration.node["talos-wk02"].machine_configuration
  client_configuration            = talos_machine_secrets.homelab.client_configuration
  kubeconfig_wo                   = ephemeral.talos_cluster_kubeconfig.admin.kubeconfig_raw
  ignore_kubernetes_upgrade_drift = true
}

resource "talos_machine" "wk01" {
  depends_on = [talos_machine.wk02]

  node                            = var.nodes["talos-wk01"].address
  image                           = local.images["talos-wk01"]
  machine_configuration_wo        = ephemeral.talos_machine_configuration.node["talos-wk01"].machine_configuration
  client_configuration            = talos_machine_secrets.homelab.client_configuration
  kubeconfig_wo                   = ephemeral.talos_cluster_kubeconfig.admin.kubeconfig_raw
  ignore_kubernetes_upgrade_drift = true
}

resource "talos_machine" "cp02" {
  depends_on = [talos_machine.wk01]

  node                            = var.nodes["talos-cp02"].address
  image                           = local.images["talos-cp02"]
  machine_configuration_wo        = ephemeral.talos_machine_configuration.node["talos-cp02"].machine_configuration
  client_configuration            = talos_machine_secrets.homelab.client_configuration
  kubeconfig_wo                   = ephemeral.talos_cluster_kubeconfig.admin.kubeconfig_raw
  ignore_kubernetes_upgrade_drift = true
}

# Bootstraps etcd on a new cluster, and upgrades Kubernetes when the version changes.
resource "talos_cluster" "homelab" {
  depends_on = [talos_machine.cp02]

  node                 = local.control_plane
  client_configuration = talos_machine_secrets.homelab.client_configuration
  kubernetes_version   = var.kubernetes_version
}
