# The machine config per node: Talos defaults, plus the patches below in order.

locals {
  patches_dir    = "${path.module}/../../talos/patches"
  schematics_dir = "${path.module}/../../talos/schematics"

  # Image Factory's schematic ID is the SHA-256 of the schematic in canonical form,
  # which is how the files in talos/schematics/ are formatted.
  images = {
    for name, node in local.nodes : name => format(
      "factory.talos.dev/nocloud-installer/%s:%s",
      filesha256("${local.schematics_dir}/${node.schematic}.yaml"),
      local.talos_version,
    )
  }

  # Patches that need a value from cluster.tf. The rest are plain files.
  node_patches = {
    for name, node in local.nodes : name => [
      yamlencode({
        machine = {
          certSANs = local.cert_sans
          install = {
            disk  = "/dev/sda"
            image = local.images[name]
          }
        }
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
        routes     = [{ gateway = local.gateway }]
      }),
    ]
  }

  control_plane_patches = {
    for name, node in local.nodes : name => [
      file("${local.patches_dir}/controlplane.yaml"),
      yamlencode({
        cluster = { apiServer = { certSANs = local.cert_sans } }
        # Use only the node's own address as the kubelet's node IP
        machine = { kubelet = { nodeIP = { validSubnets = ["${node.address}/32"] } } }
      }),
    ] if node.role == "controlplane"
  }
}

ephemeral "talos_machine_configuration" "node" {
  for_each = local.nodes

  cluster_name       = local.cluster_name
  cluster_endpoint   = local.cluster_endpoint
  machine_type       = each.value.role
  machine_secrets    = local.machine_secrets
  talos_version      = local.config_format
  kubernetes_version = local.kubernetes_version

  config_patches = concat(
    [file("${local.patches_dir}/all.yaml")],
    local.node_patches[each.key],
    lookup(local.control_plane_patches, each.key, []),
    [for patch in each.value.patches : file("${local.patches_dir}/${patch}.yaml")],
  )
}
