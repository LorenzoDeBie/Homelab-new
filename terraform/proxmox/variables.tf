variable "proxmox_endpoint" {
  description = "Proxmox API endpoint URL"
  type        = string
  # Example: "https://192.168.30.10:8006/api2/json"
}

variable "talos_iso_path" {
  description = "Path to Talos ISO on Proxmox storage (e.g., local:iso/talos-v1.12.1-amd64.iso). ISO must be pre-uploaded."
  type        = string
  default     = "local:iso/talos-v1.12.1-amd64.iso"
}

variable "worker_nodes" {
  description = "Map of Talos worker node VM definitions"
  type = map(object({
    proxmox_node = string
    vm_id        = number
    vm_name      = string
    vm_cores     = number
    vm_memory    = number
    vm_disk_size = number
    vm_storage   = string
    vm_bridge    = string
    vm_vlan_tag  = number

    # Optional second disk, surfaced in Talos as a user volume and consumed by
    # local-path-provisioner. Omit both to give the node no data disk.
    vm_data_disk_size = optional(number)
    vm_data_storage   = optional(string)

    # Raw QEMU args, e.g. the Intel IGD OpRegion flag required for iGPU
    # passthrough. Declared here so Terraform does not strip it on apply.
    vm_args = optional(string)

    # PCI device to pass through as hostpci0, e.g. "0000:00:02.0" for an Intel
    # iGPU. This MUST be declared rather than set on the hypervisor: the
    # provider writes the full device list from state on every in-place update,
    # so a device it does not know about is removed. That is exactly how
    # talos-wk01 lost its iGPU on 2026-08-16 and failed to boot, because
    # vm_args still referenced the hostpci0 that had just been stripped.
    vm_hostpci = optional(string)
  }))
  default = {}
}

variable "control_plane_nodes" {
  description = "Map of additional Talos control plane node VM definitions"
  type = map(object({
    proxmox_node = string
    vm_id        = number
    vm_name      = string
    vm_cores     = number
    vm_memory    = number
    vm_disk_size = number
    vm_storage   = string
    vm_bridge    = string
    vm_vlan_tag  = number
  }))
  default = {}
}
