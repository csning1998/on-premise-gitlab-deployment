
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

# Service credentials and per-role Vault Agent identities
locals {
  role_vault_agent_identities = {
    for role, base in module.context.all_vault_agent_identity_bases : role => merge(base, {
      secret_id = vault_approle_auth_backend_role_secret_id.component_agents[role].secret_id
    })
  }

  sec_vault_agent_identity = local.role_vault_agent_identities[var.primary_role]
}

# Ansible Configuration
locals {
  ansible_template_config = {
    service_identifier             = module.context.svc_identity.cluster_name
    platform_postgres_cluster_name = lookup(var.target_clusters, "praefect-patroni", "") != "" ? var.target_clusters["praefect-patroni"] : ""
    platform_etcd_cluster_name     = lookup(var.target_clusters, "praefect-patroni", "") != "" ? var.target_clusters["praefect-patroni"] : ""

    platform_postgres_vip = module.context.network_infrastructure_map["praefect-patroni"].lb_config.vip
    platform_postgres_client_cidrs = compact([
      module.context.network_infrastructure_map["praefect-patroni"].network.hostonly.cidr,
      module.context.network_infrastructure_map["praefect"].network.hostonly.cidr,
      data.terraform_remote_state.load_balancer.outputs.infrastructure_map["core-gitlab-frontend"].network.hostonly.cidr,
    ])
    platform_etcd_client_cidrs = compact([
      module.context.network_infrastructure_map["praefect-patroni"].network.hostonly.cidr,
    ])
    vault_vip                    = module.context.vault_sys_vip
    utils_asymmetric_routing_mss = module.context.global_mss

    gitaly_ha_vip       = module.context.network_infrastructure_map["gitaly"].lb_config.vip
    praefect_ha_vip     = module.context.network_infrastructure_map["praefect"].lb_config.vip
    gitlab_frontend_vip = data.terraform_remote_state.load_balancer.outputs.infrastructure_map["core-gitlab-frontend"].lb_config.vip

    gitaly_static_routes = [
      for name, vip in data.terraform_remote_state.load_balancer.outputs.infrastructure_vips : {
        to     = "${vip}/32"
        via    = module.context.network_infrastructure_map["gitaly"].lb_config.vip
        metric = 100
      }
      if contains(["vault-frontend", "gitlab-frontend", "gitlab-praefect"], name)
    ]

    praefect_static_routes = [
      for name, vip in data.terraform_remote_state.load_balancer.outputs.infrastructure_vips : {
        to     = "${vip}/32"
        via    = module.context.network_infrastructure_map["praefect"].lb_config.vip
        metric = 100
      }
      if contains(["vault-frontend", "gitlab-frontend", "gitlab-gitaly", "gitlab-praefect-patroni"], name)
    ]

    platform_postgres_static_routes = [
      for name, vip in data.terraform_remote_state.load_balancer.outputs.infrastructure_vips : {
        to     = "${vip}/32"
        via    = module.context.network_infrastructure_map["praefect-patroni"].lb_config.vip
        metric = 100
      }
      if contains(["vault-downstream-frontend", "gitlab-praefect"], name)
    ]

    postgres_vault_role_key = "praefect-patroni"
  }

  ansible_extra_config = {
    gitlab_external_url                    = "https://${data.terraform_remote_state.vault_pki.outputs.global_pki_map["gitlab-frontend"].dns_san[0]}"
    gitlab_shell_secret                    = data.vault_kv_secret_v2.gitaly_secrets.data["gitlab_shell_secret"]
    gitaly_auth_token                      = data.vault_kv_secret_v2.gitaly_secrets.data["gitaly_token"]
    praefect_external_token                = lookup(data.vault_kv_secret_v2.gitaly_secrets.data, "praefect_external_token", null)
    platform_postgres_praefect_db_password = lookup(data.vault_kv_secret_v2.gitaly_secrets.data, "praefect_db_password", null)
    platform_postgres_replication_password = data.vault_kv_secret_v2.postgres_secrets.data["pg_replication_password"]
    platform_postgres_superuser_password   = data.vault_kv_secret_v2.postgres_secrets.data["pg_superuser_password"]
    pg_vrrp_secret                         = data.vault_kv_secret_v2.postgres_secrets.data["pg_vrrp_secret"]
    vault_agent_cert_ttl                   = tostring(data.terraform_remote_state.vault_pki.outputs.pki_configuration.lease_durations.agent)

    vault_agent_identities_json = base64encode(jsonencode({
      for role, id in local.role_vault_agent_identities : role => {
        vault_downstream_url        = id.vault_endpoint
        vault_downstream_role_name  = id.role_name
        vault_downstream_auth_mount = id.auth_path
        vault_agent_common_name     = id.common_name
      }
    }))
  }
}
