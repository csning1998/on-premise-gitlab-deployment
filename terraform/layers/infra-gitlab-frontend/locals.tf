
# The remote state reads take TF_HTTP_USERNAME and TF_HTTP_PASSWORD from the environment, which vault-proxy-env exports.
locals {
  _state_base = "https://gitlab.com/api/v4/projects/82448331/terraform/state"
}

# Provider prerequisites: Must be defined as root-level locals because provider blocks cannot reference module outputs.
locals {
  sys_vault_endpoint  = "https://${data.terraform_remote_state.vault_pki.outputs.vault_service_vip}:443"
  vault_pki_cert_path = data.terraform_remote_state.vault_pki.outputs.bootstrap_ca_b64.path
}

# Since Kubeadm requires role-differentiated node name prefixes (master/worker), the provision module
# can generate distinct node names such as core-gitlab-frontend-master-00 and -worker-10.
locals {
  kubeadm_node_identities = {
    for role, identity in module.context.node_identities : role => merge(identity, {
      node_name_prefix = "${identity.cluster_name}-${role}"
    })
  }
}

# Vault Agent identity
locals {
  sec_vault_agent_identity = merge(module.context.vault_agent_identity_base, {
    secret_id = vault_approle_auth_backend_role_secret_id.kubeadm_agent.secret_id
  })
}

# Cross-layer dependency: Harbor registry PKI key is determined at runtime from bootstrapper state.
locals {
  registry_pki_key = data.terraform_remote_state.harbor_bootstrapper.outputs.pki_key
}

# Ansible Configuration
locals {
  ansible_template_config = {
    platform_kubeadm_cluster_name = module.context.svc_identity.cluster_name

    platform_kubeadm_master_ips = [
      for node_suffix, node_data in var.service_config["master"].nodes :
      cidrhost(module.context.primary_net_config.network.hostonly.cidr, node_data.ip_suffix)
    ]
    platform_kubeadm_vip          = module.context.primary_net_config.lb_config.vip
    platform_kubeadm_pod_cidr     = var.kubernetes_cluster_configuration.pod_subnet
    platform_kubeadm_service_cidr = module.context.svc_network.service_cidr
    utils_asymmetric_routing_mss  = module.context.global_mss

    platform_kubeadm_registry_host             = data.terraform_remote_state.vault_pki.outputs.global_pki_map[local.registry_pki_key].dns_san[0]
    platform_kubeadm_registry_vip              = data.terraform_remote_state.load_balancer.outputs.infrastructure_vips["harbor-upstream-frontend"]
    platform_kubeadm_image_repository          = "${data.terraform_remote_state.load_balancer.outputs.infrastructure_vips["harbor-upstream-frontend"]}/${data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["k8s_io"].project_name}"
    platform_kubeadm_dns_image_repository      = "${data.terraform_remote_state.load_balancer.outputs.infrastructure_vips["harbor-upstream-frontend"]}/${data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["k8s_io"].project_name}/coredns"
    platform_kubeadm_http_nodeport             = module.context.primary_net_config.lb_config.ports["ingress-http"].backend_port
    platform_kubeadm_https_nodeport            = module.context.primary_net_config.lb_config.ports["ingress-https"].backend_port
    platform_kubeadm_docker_registry_proxy     = data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["docker_hub"].project_name
    platform_kubeadm_kubernetes_registry_proxy = data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["k8s_io"].project_name
    platform_kubeadm_quay_registry_proxy       = data.terraform_remote_state.harbor_proxy.outputs.proxy_caches["quay_io"].project_name

    platform_kubeadm_static_routes = [
      for name, vip in data.terraform_remote_state.load_balancer.outputs.infrastructure_vips : {
        to     = "${vip}/32"
        via    = module.context.primary_net_config.lb_config.vip
        metric = 100
      }
      if contains([
        "vault-downstream-frontend", "keycloak-frontend",
        "harbor-upstream-frontend", "harbor-frontend",
        "gitlab-postgres", "gitlab-redis", "gitlab-minio", "gitlab-gitaly", "gitlab-praefect",
        "observability-frontend"
      ], name)
    ]
  }

  ansible_extra_config = {
    vault_downstream_ca_cert_b64 = local.sec_vault_agent_identity.ca_cert_b64
    vault_downstream_url         = module.context.sys_vault_endpoint
    vault_downstream_role_name   = local.sec_vault_agent_identity.role_name
    vault_downstream_auth_mount  = local.sec_vault_agent_identity.auth_path
    vault_agent_common_name      = local.sec_vault_agent_identity.common_name
    vault_agent_cert_ttl         = data.terraform_remote_state.vault_pki.outputs.pki_configuration.lease_durations.agent
    service_name                 = module.context.primary_context.s_name
  }
}
