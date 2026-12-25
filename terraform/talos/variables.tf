variable "cluster_name" {
  type        = string
  description = "Name of the Talos and Kubernetes cluster."
}

variable "config_format" {
  type        = string
  description = "Machine config format, as a Talos minor. Newer Talos accepts older formats. From v1.14 on, the format moves most settings to documents of their own, and the patches must move with it."
}

variable "extra_cert_sans" {
  type        = list(string)
  description = "Names on the Talos and Kubernetes API certificates, besides the control plane's address."
  default     = []
}

variable "gateway" {
  type        = string
  description = "Default gateway of the nodes."
}

variable "kubernetes_version" {
  type        = string
  description = "Kubernetes version, with a leading v."
}

variable "nodes" {
  type = map(object({
    role          = string
    address       = string
    schematic     = string
    image_version = string
    patches       = optional(list(string), [])
  }))
  description = <<-EOT
    The nodes, by hostname. There must be exactly one control plane.
    - role:          controlplane or worker
    - address:       IPv4 address, in a /24
    - schematic:     a file in talos/schematics/, sets the system extensions
    - image_version: Talos version, with a leading v
    - patches:       extra files in talos/patches/, for this node only
  EOT

  validation {
    condition     = length([for node in var.nodes : node if node.role == "controlplane"]) == 1
    error_message = "Exactly one node must have the role controlplane."
  }
}
