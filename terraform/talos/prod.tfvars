# What the cluster should look like. This is the file to edit for an upgrade or a
# new node. See talos/UPGRADE.md for the steps, and variables.tf for what each value
# means. This file is public: no secrets here.

cluster_name = "homelab"

# Change one of these at a time, one minor version at a time.
talos_version      = "v1.12.5"
kubernetes_version = "v1.35.12"

# Stays put during a Talos upgrade.
config_format = "v1.12"

# A new node also needs a talos_machine block in main.tf.
nodes = {
  talos-cp02 = {
    role      = "controlplane"
    address   = "192.168.40.51"
    schematic = "base"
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
  }
  talos-wk03 = {
    role      = "worker"
    address   = "192.168.40.54"
    schematic = "base"
  }
}

gateway         = "192.168.40.1"
extra_cert_sans = ["talos.int.lorenzodebie.be"]
