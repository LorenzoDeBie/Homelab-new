terraform {
  # >= 1.11 for write-only arguments
  required_version = ">= 1.11"

  # The settings come from the git-ignored talos.s3.tfbackend. See terraform/README.md.
  backend "s3" {}

  required_providers {
    talos = {
      source  = "siderolabs/talos"
      version = "0.12.0"
    }
  }
}
