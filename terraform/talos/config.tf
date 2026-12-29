# The machine config per node: Talos defaults, plus the patches below in order.

locals {
  patches_dir = "${path.module}/../../talos/patches"

  # Patches that need a value from prod.tfvars. The rest are plain files.
  node_patches = {
    for name, node in var.nodes : name => [
      yamlencode({
        machine = { certSANs = local.cert_sans }
      }),
      yamlencode({
        apiVersion   = "v1alpha1"
        kind         = "UnattendedInstallConfig"
        installer    = { image = local.images[name] }
        provisioning = { diskSelector = { match = "disk.dev_path == \"/dev/sda\"" } }
      }),
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "HostnameConfig"
        hostname   = name
        auto       = "off"
      }),
      # ethSel0 is defined in talos/patches/all.yaml
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "LinkConfig"
        name       = "ethSel0"
        mtu        = 1500
        addresses  = [{ address = "${node.address}/24" }]
        routes     = [{ gateway = var.gateway }]
      }),
    ]
  }

  control_plane_patches = {
    for name, node in var.nodes : name => [
      file("${local.patches_dir}/controlplane.yaml"),
      yamlencode({
        apiVersion    = "v1alpha1"
        kind          = "KubeAPIServerConfig"
        certExtraSANs = local.cert_sans
      }),
      # Use only the node's own address as the kubelet's node IP
      yamlencode({
        apiVersion = "v1alpha1"
        kind       = "KubeNodeConfig"
        nodeIP     = { validSubnets = ["${node.address}/32"] }
      }),
    ] if node.role == "controlplane"
  }
}

ephemeral "talos_machine_configuration" "node" {
  for_each = var.nodes

  cluster_name       = var.cluster_name
  cluster_endpoint   = local.cluster_endpoint
  machine_type       = each.value.role
  machine_secrets    = talos_machine_secrets.homelab.machine_secrets
  talos_version      = var.talos_version
  kubernetes_version = var.kubernetes_version

  config_patches = concat(
    [file("${local.patches_dir}/all.yaml")],
    local.node_patches[each.key],
    lookup(local.control_plane_patches, each.key, []),
    [for patch in each.value.patches : file("${local.patches_dir}/${patch}.yaml")],
  )
}
