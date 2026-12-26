
# K8s Infrastructure Secrets (Dynamic via Cert-Manager)
module "platform_mtls_certificate" {
  source = "../../modules/kubernetes-addons/platform-mtls-certificate"

  name         = local.postgres_ca
  namespace    = kubernetes_namespace.gitlab_ns.metadata[0].name
  common_name  = local.gitlab_frontend_fqdn
  issuer_name  = local.issuer_name
  issuer_kind  = local.issuer_kind
  duration     = local.vault_pki_lease_default
  renew_before = local.vault_pki_lease_agent
}

resource "kubernetes_namespace" "gitlab_ns" {
  metadata {
    name = var.gitlab_helm_config.namespace
  }
}

resource "kubernetes_namespace" "observability" {
  metadata {
    name = "observability"
  }
}

module "gitlab_core" {
  source = "../../modules/kubernetes-addons/helm-chart-gitlab"
  depends_on = [
    module.platform_mtls_certificate,
    kubernetes_namespace.gitlab_ns,
    kubernetes_secret.gitlab_keycloak_oidc,
    kubernetes_manifest.gitlab_rails_secret_eso,
  ]

  # Helm Deployment Configuration
  helm_config = {
    version        = var.gitlab_helm_config.version
    namespace      = kubernetes_namespace.gitlab_ns.metadata[0].name
    timeout        = 1500
    image_registry = local.harbor_registry
    chart_project  = local.helm_chart_project
  }

  # HCL declaration for Reloader annotations
  helm_values_override = local.gitlab_reloader_annotations

  # GitLab Application Configuration
  gitlab_config = {
    hostname             = local.gitlab_frontend_fqdn
    edition              = "ce"
    dns_sans             = local.state.vault_pki.global_pki_map["gitlab-frontend"].dns_san
    omniauth_secret_name = local.gitlab_config.omniauth_secret_name
    rails_secret_name    = local.gitlab_config.rails_secret_name
  }

  # Trust Engine Integration
  ingress_config = {
    class_name      = var.gitlab_helm_config.ingress_class
    tls_secret_name = var.gitlab_helm_config.tls_secret_name
    issuer_name     = local.issuer_name
    issuer_kind     = local.issuer_kind
  }

  certificate_config = {
    duration     = local.state.vault_pki.pki_configuration.lease_durations.default
    renew_before = local.state.vault_pki.pki_configuration.lease_durations.agent
  }

  image_registry = {
    registry   = local.gitlab_image_registry
    repository = local.gitlab_image_repository
  }

  # External Services Connection
  external_services = {
    postgres = {
      host       = local.postgres_fqdn
      port       = local.gitlab_db.port
      password   = local.gitlab_db.password
      username   = local.gitlab_db.username
      database   = local.gitlab_db.database
      ssl_secret = module.platform_mtls_certificate.secret_name
    }

    redis = {
      host     = local.redis_fqdn
      port     = local.redis_port
      password = local.redis_password
      scheme   = "rediss"
    }

    minio = {
      hostname   = local.minio_fqdn
      endpoint   = local.minio_address
      access_key = ""
      secret_key = ""
      region     = local.s3_region
      buckets = {
        for func_key, bucket_name in local.minio_function_map : func_key => {
          name       = bucket_name
          access_key = data.vault_kv_secret_v2.gitlab_s3[func_key].data["access_key"]
          secret_key = data.vault_kv_secret_v2.gitlab_s3[func_key].data["secret_key"]
        }
      }
    }

    gitaly = {
      external_address = local.gitaly_endpoint
    }
  }

  # Internal Secrets of Rails, Gitaly, etc.
  # Sourced persistently from infra-* via Vault to support data-safe Greenfield rebuilds
  gitlab_secrets = {
    "rails-secret" = {
      key   = "secret"
      value = data.vault_kv_secret_v2.gitlab_internal_secrets.data["rails_secret_key"]
    }
    "root-password" = {
      key   = "secret"
      value = data.vault_kv_secret_v2.gitlab_internal_secrets.data["root_password"]
    }
    "shell-secret" = {
      key   = "secret"
      value = data.vault_kv_secret_v2.gitaly_secrets.data["gitlab_shell_secret"]
    }
    "gitaly-secret" = {
      key = "token"
      # When Praefect is deployed, GitLab Rails connects to the Praefect VIP using
      # praefect_external_token. When standalone, it connects directly to Gitaly
      # using gitaly_token. The decision mirrors local.gitaly_endpoint.
      value = local.has_praefect ? data.vault_kv_secret_v2.gitaly_secrets.data["praefect_external_token"] : data.vault_kv_secret_v2.gitaly_secrets.data["gitaly_token"]
    }
  }

  gitlab_shell_node_port = local.shell_port
  ca_bundle              = local.ca_bundle_config
}

module "alloy_client_cert" {
  source     = "../../modules/kubernetes-addons/platform-mtls-certificate"
  depends_on = [kubernetes_namespace.observability]

  name         = "alloy-client-cert"
  namespace    = kubernetes_namespace.observability.metadata[0].name
  common_name  = local.mimir_fqdn
  dns_sans     = []
  issuer_name  = local.issuer_name
  issuer_kind  = local.issuer_kind
  duration     = local.vault_pki_lease_default
  renew_before = local.vault_pki_lease_agent
}

module "alloy" {
  source = "../../../../platform-observability/terraform/modules/kubernetes-addons/helm-chart-alloy"
  depends_on = [
    module.alloy_client_cert,
    kubernetes_namespace.observability,
    module.minio_metrics_token
  ]

  helm_config = {
    version          = var.alloy_version
    namespace        = kubernetes_namespace.observability.metadata[0].name
    timeout          = 300
    image_registry   = local.harbor_registry
    chart_project    = local.helm_chart_project
    image_repository = local.harbor_docker_proxy
  }

  alloy_config = {
    remote_write_url      = local.mimir_remote_write_url
    loki_push_url         = local.loki_push_url
    cluster_label         = local.mimir_tenant_id
    tenant_id             = local.mimir_tenant_id
    mtls_cert_secret_name = module.alloy_client_cert.secret_name
  }

  workhorse_scrape_enabled = true

  guest_scrape_targets = concat(
    [
      {
        address = "${local.postgres_vip}:${local.postgres_exporter_port}",
        job     = "gitlab-postgres-exporter",
        labels  = { component = "postgres" }
      },
      {
        address = "${local.redis_vip}:${local.redis_exporter_port}",
        job     = "gitlab-redis-exporter",
        labels  = { component = "redis" }
      },
    ],
    [for ip in local.etcd_ips : {
      address = "${ip}:${local.etcd_client_port}"
      job     = "gitlab-etcd"
      labels  = { component = "etcd", instance = ip }
    }],
    [for ip in local.gitaly_ips : {
      address = "${ip}:${local.gitaly_metrics_port}"
      job     = "gitlab-gitaly"
      labels  = { component = "gitaly", instance = ip }
    }],
    local.has_praefect ? [for ip in local.praefect_ips : {
      address = "${ip}:${local.praefect_metrics_port}"
      job     = "gitlab-praefect"
      labels  = { component = "praefect", instance = ip }
    }] : [],
    local.has_praefect ? [for ip in local.praefect_patroni_ips : {
      address = "${ip}:${local.praefect_patroni_pg_exp_port}"
      job     = "gitlab-praefect-patroni-postgres"
      labels  = { component = "praefect-patroni-postgres", instance = ip }
    }] : [],
    local.has_praefect ? [for ip in local.praefect_patroni_ips : {
      address = "${ip}:${local.praefect_patroni_etcd_port}"
      job     = "gitlab-praefect-patroni-etcd"
      labels  = { component = "praefect-patroni-etcd", instance = ip }
    }] : [],
    flatten([
      for component, ips in local.node_exporter_ip_groups : [
        for ip in ips : {
          address = "${ip}:${local.node_exporter_port}"
          job     = "gitlab-node"
          labels  = { component = component, instance = ip }
        }
      ]
    ])
  )

  minio_scrape_targets = [{
    address = "${local.minio_vip}:${local.minio_metrics_port}"
    job     = "gitlab-minio"
    labels  = { component = "minio" }
  }]
  minio_metrics_token_secret_name = "alloy-minio-metrics-token"
}

module "kube_state_metrics" {
  source     = "../../../../platform-observability/terraform/modules/kubernetes-addons/helm-chart-kube-state-metrics"
  depends_on = [kubernetes_namespace.observability]

  helm_config = {
    version          = var.kube_state_metrics_version
    namespace        = kubernetes_namespace.observability.metadata[0].name
    timeout          = 300
    image_registry   = local.harbor_registry
    chart_project    = local.helm_chart_project
    image_repository = local.harbor_k8s_proxy
  }
}
