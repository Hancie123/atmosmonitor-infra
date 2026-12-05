resource "random_id" "app_key" {
  byte_length = 32
}

resource "random_password" "internal_token" {
  length  = 48
  special = false
}

resource "azurerm_container_app_environment" "main" {
  name                       = "cae-${local.name}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id
  infrastructure_subnet_id   = azurerm_subnet.apps.id
  tags                       = local.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }
}

locals {
  mysql_host = azurerm_mysql_flexible_server.main.fqdn
  public_url = "https://${azurerm_container_app.gateway.ingress[0].fqdn}"

  # Core (Laravel): the web app, the migration job and the scheduled jobs share this configuration.
  core_env = {
    APP_NAME             = "AtmosMonitor"
    APP_ENV              = "production"
    APP_DEBUG            = "false"
    APP_URL              = local.public_url
    LOG_CHANNEL          = "stderr"
    LOG_LEVEL            = "info"
    DB_CONNECTION        = "mysql"
    DB_HOST              = local.mysql_host
    DB_PORT              = "3306"
    DB_DATABASE          = azurerm_mysql_flexible_database.core.name
    DB_USERNAME          = azurerm_mysql_flexible_server.main.administrator_login
    MYSQL_ATTR_SSL_CA    = "/etc/ssl/certs/ca-certificates.crt"
    SESSION_DRIVER       = "database"
    CACHE_STORE          = "database"
    QUEUE_CONNECTION     = "database"
    INERTIA_SSR_ENABLED  = "false"
    RUN_MIGRATIONS       = "false"
    ATMOS_ALERTS_URL     = "http://alerts"
    ATMOS_ALERTS_TIMEOUT = "2"
  }

  core_secrets = {
    app-key        = "base64:${random_id.app_key.b64_std}"
    db-password    = random_password.mysql_admin.result
    internal-token = random_password.internal_token.result
  }

  core_secret_env = {
    APP_KEY              = "app-key"
    DB_PASSWORD          = "db-password"
    ATMOS_INTERNAL_TOKEN = "internal-token"
  }

  registry_secret = local.private_registry ? { registry-password = var.registry_password } : {}

  # NestJS services
  broker_env = {
    BROKER_DRIVER        = "servicebus"
    SERVICEBUS_NAMESPACE = "${azurerm_servicebus_namespace.main.name}.servicebus.windows.net"
    QUEUE_TELEMETRY      = azurerm_servicebus_queue.queue["telemetry"].name
    QUEUE_ALERTS         = azurerm_servicebus_queue.queue["alerts"].name
    CORE_URL             = "http://core"
  }
}

# ---------------------------------------------------------------------------
# gateway: the only public endpoint (HTTPS with a managed certificate on *.azurecontainerapps.io)
# ---------------------------------------------------------------------------
resource "azurerm_container_app" "gateway" {
  name                         = "gateway"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  dynamic "secret" {
    for_each = local.registry_secret
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "registry" {
    for_each = local.private_registry ? [1] : []
    content {
      server               = local.registry_server
      username             = var.registry_username
      password_secret_name = "registry-password"
    }
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    transport        = "auto"

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = 5

    container {
      name   = "gateway"
      image  = local.images.gateway
      cpu    = 0.25
      memory = "0.5Gi"

      # Internal apps are reached by name inside the environment (port 80 → their target port).
      env {
        name  = "CORE_UPSTREAM"
        value = "core"
      }
      env {
        name  = "INGESTION_UPSTREAM"
        value = "ingestion"
      }
      env {
        name  = "FRONTEND_UPSTREAM"
        value = "frontend"
      }

      liveness_probe {
        transport = "HTTP"
        port      = 8080
        path      = "/gateway/health"
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "100"
    }
  }
}

# ---------------------------------------------------------------------------
# frontend (React SPA): static files behind the gateway, internal only
# ---------------------------------------------------------------------------
resource "azurerm_container_app" "frontend" {
  name                         = "frontend"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  dynamic "secret" {
    for_each = local.registry_secret
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "registry" {
    for_each = local.private_registry ? [1] : []
    content {
      server               = local.registry_server
      username             = var.registry_username
      password_secret_name = "registry-password"
    }
  }

  ingress {
    external_enabled           = false
    target_port                = 8080
    transport                  = "http"
    allow_insecure_connections = true

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = 3

    container {
      name   = "frontend"
      image  = local.images.frontend
      cpu    = 0.25
      memory = "0.5Gi"

      liveness_probe {
        transport = "HTTP"
        port      = 8080
        path      = "/healthz"
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "200"
    }
  }
}

# ---------------------------------------------------------------------------
# core (Laravel): website, admin, locations, air-quality sync, device registry
# ---------------------------------------------------------------------------
resource "azurerm_container_app" "core" {
  name                         = "core"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  dynamic "secret" {
    for_each = merge(local.core_secrets, local.registry_secret)
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "registry" {
    for_each = local.private_registry ? [1] : []
    content {
      server               = local.registry_server
      username             = var.registry_username
      password_secret_name = "registry-password"
    }
  }

  ingress {
    external_enabled           = false
    target_port                = 8080
    transport                  = "http"
    allow_insecure_connections = true

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = 4

    container {
      name   = "core"
      image  = local.images.core
      cpu    = 0.5
      memory = "1Gi"

      dynamic "env" {
        for_each = local.core_env
        content {
          name  = env.key
          value = env.value
        }
      }

      dynamic "env" {
        for_each = local.core_secret_env
        content {
          name        = env.key
          secret_name = env.value
        }
      }

      liveness_probe {
        transport        = "HTTP"
        port             = 8080
        path             = "/up"
        initial_delay    = 10
        interval_seconds = 30
      }

      # /up, not /health: /health needs migrated tables, and migrations run as a job after the
      # first revision is up. /health is checked by the deploy workflow's smoke test instead.
      readiness_probe {
        transport        = "HTTP"
        port             = 8080
        path             = "/up"
        interval_seconds = 15
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "50"
    }
  }
}

# ---------------------------------------------------------------------------
# ingestion (NestJS): device API, scales on concurrent HTTP requests
# ---------------------------------------------------------------------------
resource "azurerm_container_app" "ingestion" {
  name                         = "ingestion"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.service["ingestion"].id]
  }

  dynamic "secret" {
    for_each = merge({ internal-token = random_password.internal_token.result }, local.registry_secret)
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "registry" {
    for_each = local.private_registry ? [1] : []
    content {
      server               = local.registry_server
      username             = var.registry_username
      password_secret_name = "registry-password"
    }
  }

  ingress {
    external_enabled           = false
    target_port                = 3000
    transport                  = "http"
    allow_insecure_connections = true

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = var.ingestion_max_replicas

    container {
      name   = "ingestion"
      image  = local.images.ingestion
      cpu    = 0.25
      memory = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.broker_env, {
          PORT              = "3000"
          AZURE_CLIENT_ID   = azurerm_user_assigned_identity.service["ingestion"].client_id
          DEVICE_RATE_LIMIT = "30"
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      env {
        name        = "ATMOS_INTERNAL_TOKEN"
        secret_name = "internal-token"
      }

      liveness_probe {
        transport = "HTTP"
        port      = 3000
        path      = "/health"
      }

      readiness_probe {
        transport = "HTTP"
        port      = 3000
        path      = "/health/ready"
      }
    }

    http_scale_rule {
      name                = "http"
      concurrent_requests = "100"
    }
  }

  depends_on = [azurerm_role_assignment.queues]
}

# ---------------------------------------------------------------------------
# processor (NestJS): queue worker, no ingress. KEDA scales it on telemetry
# queue length, down to zero replicas when the queue is empty.
# ---------------------------------------------------------------------------
resource "azurerm_container_app" "processor" {
  name                         = "processor"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.service["processor"].id]
  }

  dynamic "secret" {
    for_each = merge({
      internal-token       = random_password.internal_token.result
      servicebus-keda-conn = azurerm_servicebus_namespace_authorization_rule.keda.primary_connection_string
    }, local.registry_secret)
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "registry" {
    for_each = local.private_registry ? [1] : []
    content {
      server               = local.registry_server
      username             = var.registry_username
      password_secret_name = "registry-password"
    }
  }

  template {
    min_replicas = 0
    max_replicas = var.processor_max_replicas

    container {
      name   = "processor"
      image  = local.images.processor
      cpu    = 0.25
      memory = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.broker_env, {
          PORT                  = "3001"
          AZURE_CLIENT_ID       = azurerm_user_assigned_identity.service["processor"].client_id
          PROCESSOR_CONCURRENCY = "10"
          ALERT_AQI_THRESHOLD   = tostring(var.alert_aqi_threshold)
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      env {
        name        = "ATMOS_INTERNAL_TOKEN"
        secret_name = "internal-token"
      }

      liveness_probe {
        transport = "HTTP"
        port      = 3001
        path      = "/health"
      }
    }

    custom_scale_rule {
      name             = "telemetry-queue"
      custom_rule_type = "azure-servicebus"
      metadata = {
        queueName    = azurerm_servicebus_queue.queue["telemetry"].name
        namespace    = azurerm_servicebus_namespace.main.name
        messageCount = tostring(var.processor_queue_messages_per_replica)
      }

      authentication {
        secret_name       = "servicebus-keda-conn"
        trigger_parameter = "connection"
      }
    }
  }

  depends_on = [azurerm_role_assignment.queues, azurerm_container_app.core]
}

# ---------------------------------------------------------------------------
# alerts (NestJS): consumes alert events, owns the `alerts` database, internal read API
# ---------------------------------------------------------------------------
resource "azurerm_container_app" "alerts" {
  name                         = "alerts"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  workload_profile_name        = "Consumption"
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.service["alerts"].id]
  }

  dynamic "secret" {
    for_each = merge(
      { db-password = random_password.mysql_admin.result },
      var.alert_webhook_url != "" ? { alert-webhook-url = var.alert_webhook_url } : {},
      local.registry_secret,
    )
    content {
      name  = secret.key
      value = secret.value
    }
  }

  dynamic "registry" {
    for_each = local.private_registry ? [1] : []
    content {
      server               = local.registry_server
      username             = var.registry_username
      password_secret_name = "registry-password"
    }
  }

  ingress {
    external_enabled           = false
    target_port                = 3002
    transport                  = "http"
    allow_insecure_connections = true

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    min_replicas = 1
    max_replicas = 3

    container {
      name   = "alerts"
      image  = local.images.alerts
      cpu    = 0.25
      memory = "0.5Gi"

      dynamic "env" {
        for_each = merge(local.broker_env, {
          PORT                   = "3002"
          AZURE_CLIENT_ID        = azurerm_user_assigned_identity.service["alerts"].client_id
          ALERTS_DB_HOST         = local.mysql_host
          ALERTS_DB_DATABASE     = azurerm_mysql_flexible_database.alerts.name
          ALERTS_DB_USERNAME     = azurerm_mysql_flexible_server.main.administrator_login
          ALERTS_DB_SSL_CA       = "/etc/ssl/certs/ca-certificates.crt"
          ALERT_COOLDOWN_MINUTES = "60"
        })
        content {
          name  = env.key
          value = env.value
        }
      }

      env {
        name        = "ALERTS_DB_PASSWORD"
        secret_name = "db-password"
      }

      dynamic "env" {
        for_each = var.alert_webhook_url != "" ? [1] : []
        content {
          name        = "ALERT_WEBHOOK_URL"
          secret_name = "alert-webhook-url"
        }
      }

      liveness_probe {
        transport = "HTTP"
        port      = 3002
        path      = "/health"
      }

      readiness_probe {
        transport = "HTTP"
        port      = 3002
        path      = "/health/ready"
      }
    }
  }

  depends_on = [azurerm_role_assignment.queues]
}
