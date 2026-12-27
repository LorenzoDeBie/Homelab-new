# What the cluster should look like. This is the file to edit for an upgrade or a
# new node. See talos/UPGRADE.md for the steps, and variables.tf for what each value
# means. This file is public: no secrets here.

cluster_name = "homelab"

# The version of the machine config, not of the nodes. See "Config version" in
# talos/UPGRADE.md before you raise it.
talos_version = "v1.13"

# Upgrade either Kubernetes or Talos (image_version below), one minor version at a time.
kubernetes_version = "v1.35.2"

# A new node also needs a talos_machine block in main.tf.
nodes = {
  talos-cp02 = {
    role          = "controlplane"
    address       = "192.168.40.51"
    schematic     = "base"
    image_version = "v1.13.14"
  }
  talos-wk01 = {
    role          = "worker"
    address       = "192.168.40.52"
    schematic     = "gpu"
    image_version = "v1.13.14"
    patches       = ["plex"]
  }
  talos-wk02 = {
    role          = "worker"
    address       = "192.168.40.53"
    schematic     = "base"
    image_version = "v1.13.14"
  }
  talos-wk03 = {
    role          = "worker"
    address       = "192.168.40.54"
    schematic     = "base"
    image_version = "v1.13.14"
  }
}

gateway         = "192.168.40.1"
extra_cert_sans = ["talos.int.lorenzodebie.be"]
