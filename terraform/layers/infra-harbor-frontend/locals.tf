
# The remote state reads take TF_HTTP_USERNAME and TF_HTTP_PASSWORD from the environment, which vault-proxy-env exports.
locals {
  _state_base = "https://gitlab.com/api/v4/projects/82448331/terraform/state"
}

# Provider prerequisites: Must be defined as root-level locals because provider blocks cannot reference module outputs.
locals {
  sys_vault_endpoint  = "https://${data.terraform_remote_state.vault_pki.outputs.vault_service_vip}:443"
  vault_pki_cert_path = data.terraform_remote_state.vault_pki.outputs.bootstrap_ca_b64.path
}

# Cross-layer dependency: Harbor registry PKI key is determined at runtime from bootstrapper state.
locals {
  registry_pki_key = data.terraform_remote_state.harbor_bootstrapper.outputs.pki_key
}

# Vault Agent identity
locals {
  sec_vault_agent_identity = merge(module.context.vault_agent_identity_base, {
    secret_id = vault_approle_auth_backend_role_secret_id.microk8s_agent.secret_id
  })
}

# Ansible Configuration
locals {
  ansible_template_vars = {
    platform_microk8s_cluster_name      = module.context.svc_identity.cluster_name
    platform_microk8s_api_server_vip    = module.context.primary_net_config.lb_config.vip
    platform_microk8s_api_server_port   = module.context.svc_network.ports["api-server"].frontend_port
    platform_microk8s_pod_cidr          = module.context.svc_network.pod_cidr
    platform_microk8s_service_cidr      = module.context.svc_network.service_cidr
    platform_microk8s_allowed_subnet    = module.context.primary_net_config.network.hostonly.cidr
    platform_microk8s_nat_subnet_prefix = join(".", slice(split(".", module.context.primary_net_config.network.nat.gateway), 0, 3))
    utils_asymmetric_routing_mss        = module.context.global_mss

    platform_microk8s_static_routes = [
      for name, vip in data.terraform_remote_state.load_balancer.outputs.infrastructure_vips : {
        to     = "${vip}/32"
        via    = module.context.primary_net_config.lb_config.vip
        metric = 100
      }
      if contains([
        "vault-downstream-frontend", "keycloak-frontend",
        "harbor-upstream-frontend",
        "harbor-postgres", "harbor-redis", "harbor-minio",
        "observability-frontend"
      ], name)
    ]

    platform_microk8s_cluster_ips = [
      for node_suffix, node_data in var.service_config["frontend"].nodes :
      cidrhost(module.context.primary_net_config.network.hostonly.cidr, node_data.ip_suffix)
    ]

    platform_microk8s_registry_host             = data.terraform_remote_state.vault_pki.outputs.global_pki_map[local.registry_pki_key].dns_san[0]
    platform_microk8s_registry_vip              = data.terraform_remote_state.load_balancer.outputs.infrastructure_vips["harbor-upstream-frontend"]
    platform_microk8s_docker_registry_proxy     = data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["docker_hub"].project_name
    platform_microk8s_kubernetes_registry_proxy = data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["k8s_io"].project_name
    platform_microk8s_quay_registry_proxy       = data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["quay_io"].project_name
  }

  ansible_extra_vars = {
    vault_downstream_ca_cert_b64 = local.sec_vault_agent_identity.ca_cert_b64
    vault_downstream_url         = module.context.sys_vault_endpoint
    vault_downstream_role_name   = local.sec_vault_agent_identity.role_name
    vault_downstream_auth_mount  = local.sec_vault_agent_identity.auth_path
    vault_agent_common_name      = local.sec_vault_agent_identity.common_name
    vault_agent_cert_ttl         = data.terraform_remote_state.vault_pki.outputs.pki_configuration.lease_durations.agent
    service_name                 = "harbor"
  }
}
