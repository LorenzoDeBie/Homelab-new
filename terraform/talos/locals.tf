locals {
  # There is one control plane, so its address is the cluster's address.
  control_plane    = one([for node in var.nodes : node.address if node.role == "controlplane"])
  cluster_endpoint = "https://${local.control_plane}:6443"
  cert_sans        = concat([local.control_plane], var.extra_cert_sans)

  # Image Factory's schematic ID is the SHA-256 of the schematic in canonical form,
  # which is how the files in talos/schematics/ are formatted.
  images = {
    for name, node in var.nodes : name => format(
      "factory.talos.dev/nocloud-installer/%s:%s",
      filesha256("${path.module}/../../talos/schematics/${node.schematic}.yaml"),
      node.image_version,
    )
  }
}
