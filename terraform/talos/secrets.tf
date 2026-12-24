# Everything here is ephemeral: Terraform decrypts it in memory on each run and
# never writes it to the state or to a saved plan.

ephemeral "sops_file" "talsecret" {
  source_file = "${path.module}/../../talos/talsecret.sops.yaml"
}

locals {
  talsecret = yamldecode(ephemeral.sops_file.talsecret.raw)

  # Same values, under the names the Talos provider uses.
  machine_secrets = {
    cluster = {
      id     = local.talsecret.cluster.id
      secret = local.talsecret.cluster.secret
    }
    trustdinfo = {
      token = local.talsecret.trustdinfo.token
    }
    secrets = {
      bootstrap_token             = local.talsecret.secrets.bootstraptoken
      secretbox_encryption_secret = local.talsecret.secrets.secretboxencryptionsecret
    }
    certs = {
      etcd = {
        cert = local.talsecret.certs.etcd.crt
        key  = local.talsecret.certs.etcd.key
      }
      k8s = {
        cert = local.talsecret.certs.k8s.crt
        key  = local.talsecret.certs.k8s.key
      }
      k8s_aggregator = {
        cert = local.talsecret.certs.k8saggregator.crt
        key  = local.talsecret.certs.k8saggregator.key
      }
      k8s_serviceaccount = {
        key = local.talsecret.certs.k8sserviceaccount.key
      }
      os = {
        cert = local.talsecret.certs.os.crt
        key  = local.talsecret.certs.os.key
      }
    }
  }
}

ephemeral "talos_client_configuration" "admin" {
  cluster_name    = local.cluster_name
  machine_secrets = local.machine_secrets
}

ephemeral "talos_cluster_kubeconfig" "admin" {
  cluster_name    = local.cluster_name
  machine_secrets = local.machine_secrets
  endpoint        = local.cluster_endpoint
}

locals {
  client_configuration = ephemeral.talos_client_configuration.admin.client_configuration
  kubeconfig           = ephemeral.talos_cluster_kubeconfig.admin.kubeconfig_raw
}
