
# The remote state reads take TF_HTTP_USERNAME and TF_HTTP_PASSWORD from the environment, which vault-proxy-env exports.
locals {
  _state_base = "https://gitlab.com/api/v4/projects/82448331/terraform/state"
}

# Provider prerequisites: Must be defined as root-level locals because provider blocks cannot reference module outputs.
locals {
  sys_vault_endpoint  = "https://${data.terraform_remote_state.vault_pki.outputs.vault_service_vip}:443"
  vault_pki_cert_path = data.terraform_remote_state.vault_pki.outputs.bootstrap_ca_b64.path
}

# Credential path map alias passed through from security-pki
locals {
  credential_paths = data.terraform_remote_state.vault_pki.outputs.global_credential_paths
}

# Service-specific credentials and Vault Agent identity
locals {
  sec_app_credentials = {
    replication_password = data.vault_kv_secret_v2.creds.data["pg_replication_password"]
    superuser_password   = data.vault_kv_secret_v2.creds.data["pg_superuser_password"]
    vrrp_secret          = data.vault_kv_secret_v2.creds.data["pg_vrrp_secret"]
  }

  sec_vault_agent_identity = merge(module.context.vault_agent_identity_base, {
    secret_id = vault_approle_auth_backend_role_secret_id.postgres_agent.secret_id
  })
}

# Ansible Configuration
locals {
  ansible_template_config = {
    service_identifier             = module.context.svc_identity.cluster_name
    platform_postgres_cluster_name = module.context.svc_identity.cluster_name
    platform_etcd_cluster_name     = module.context.svc_identity.cluster_name

    platform_postgres_client_cidrs = [
      module.context.primary_net_config.network.hostonly.cidr,
      data.terraform_remote_state.load_balancer.outputs.infrastructure_map["core-gitlab-frontend"].network.hostonly.cidr,
    ]
    platform_etcd_client_cidrs = [
      module.context.primary_net_config.network.hostonly.cidr,
    ]
    vault_vip                    = module.context.vault_sys_vip
    utils_asymmetric_routing_mss = module.context.global_mss

    platform_postgres_static_routes = [
      {
        to     = "${module.context.vault_sys_vip}/32"
        via    = module.context.primary_net_config.lb_config.vip
        metric = 100
      }
    ]

    access_scope          = module.context.primary_net_config.network.hostonly.cidr
    platform_postgres_vip = module.context.primary_net_config.lb_config.vip
  }

  ansible_extra_config = {
    platform_postgres_replication_password = local.sec_app_credentials.replication_password
    platform_postgres_superuser_password   = local.sec_app_credentials.superuser_password
    pg_vrrp_secret                         = local.sec_app_credentials.vrrp_secret
    vault_agent_common_name                = local.sec_vault_agent_identity.common_name
    vault_agent_cert_ttl                   = data.terraform_remote_state.vault_pki.outputs.pki_configuration.lease_durations.agent
  }
}
