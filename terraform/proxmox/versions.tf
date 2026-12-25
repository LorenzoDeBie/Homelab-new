terraform {
  # >= 1.11 for state locking in the S3 backend without DynamoDB
  required_version = ">= 1.11"

  # The settings come from the git-ignored proxmox.s3.tfbackend. See terraform/README.md.
  backend "s3" {}

  required_providers {
    proxmox = {
      source  = "Telmate/proxmox"
      version = "3.0.2-rc10"
    }
  }
}
