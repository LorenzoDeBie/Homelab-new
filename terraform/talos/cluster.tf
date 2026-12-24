# What the cluster should look like. This is the file to edit for an upgrade or a
# new node. See talos/UPGRADE.md for the steps.

locals {
  cluster_name = "homelab"

  # Change one of these at a time, one minor version at a time.
  talos_version      = "v1.12.5"
  kubernetes_version = "v1.35.2"

  # The machine config format, as a Talos minor. Stays put during an upgrade: newer
  # Talos accepts older formats. From v1.14 on, the format moves most settings to
  # documents of their own, and the patches must move with it.
  config_format = "v1.12"

  # A new node also needs a talos_machine block in main.tf.
  # - schematic: a file in talos/schematics/, sets the node's system extensions
  # - patches:   extra files in talos/patches/, for this node only
  nodes = {
    talos-cp02 = {
      role      = "controlplane"
      address   = "192.168.40.51"
      schematic = "base"
      patches   = []
    }
    talos-wk01 = {
      role      = "worker"
      address   = "192.168.40.52"
      schematic = "gpu"
      patches   = ["plex"]
    }
    talos-wk02 = {
      role      = "worker"
      address   = "192.168.40.53"
      schematic = "base"
      patches   = []
    }
    talos-wk03 = {
      role      = "worker"
      address   = "192.168.40.54"
      schematic = "base"
      patches   = []
    }
  }

  gateway = "192.168.40.1"

  # There is one control plane, so its address is the cluster's address.
  control_plane    = local.nodes["talos-cp02"].address
  cluster_endpoint = "https://${local.control_plane}:6443"

  # Names on the Talos API and Kubernetes API certificates
  cert_sans = [local.control_plane, "talos.int.lorenzodebie.be"]
}
