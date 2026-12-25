# The VMs on Proxmox. This is the file to edit to add or resize one. See variables.tf
# for what each value means. This file is public: no secrets here. The Proxmox login
# comes from environment variables, see terraform/README.md.

proxmox_endpoint = "https://192.168.30.4:8006/api2/json"

# Upload the ISO to Proxmox by hand: the provider can't download it.
talos_iso_path = "truenas-vms:iso/talos-1_12_4_nocloud-amd64.iso"

control_plane_nodes = {
  talos_cp02 = {
    proxmox_node = "pve-beelink"
    vm_id        = 204
    vm_name      = "talos-cp02"
    vm_cores     = 2
    vm_memory    = 4096
    vm_disk_size = 60
    vm_storage   = "data-zfs"
    vm_bridge    = "vmbr0"
    vm_vlan_tag  = 40
  }
}

worker_nodes = {
  talos_wk01 = {
    proxmox_node      = "pve-beelink"
    vm_id             = 201
    vm_name           = "talos-wk01"
    vm_cores          = 4
    vm_memory         = 8192
    vm_disk_size      = 100
    vm_storage        = "data-zfs"
    vm_data_disk_size = 100
    vm_data_storage   = "data-zfs"
    vm_bridge         = "vmbr0"
    vm_vlan_tag       = 40
    # iGPU passthrough for Plex. The x-vga and rombar flags are in main.tf.
    vm_args    = "-set device.hostpci0.x-igd-opregion=on"
    vm_hostpci = "0000:00:02.0"
  }
  talos_wk02 = {
    proxmox_node      = "pve-lenovo"
    vm_id             = 202
    vm_name           = "talos-wk02"
    vm_cores          = 4
    vm_memory         = 8192
    vm_disk_size      = 100
    vm_storage        = "data-zfs"
    vm_data_disk_size = 100
    vm_data_storage   = "data-zfs"
    vm_bridge         = "vmbr0"
    vm_vlan_tag       = 40
  }
  talos_wk03 = {
    proxmox_node = "pve-asus"
    vm_id        = 203
    vm_name      = "talos-wk03"
    vm_cores     = 4
    vm_memory    = 12288
    vm_disk_size = 100
    vm_storage   = "data-zfs"
    vm_bridge    = "vmbr0"
    vm_vlan_tag  = 40
  }
}
