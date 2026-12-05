# Container Apps Jobs run core's one-off and scheduled work as separate, short-lived
# containers instead of a long-running scheduler process (a cloud-native cron).

locals {
  core_jobs = {
    # Release step: run once after each deploy (the deploy workflow does this):
    #   az containerapp job start -n migrate -g <rg>
    migrate = { args = ["php", "artisan", "migrate", "--force"], cron = null }
    # Hourly Open-Meteo sync (the same schedule as routes/console.php)
    sync = { args = ["php", "artisan", "atmos:sync"], cron = "5 * * * *" }
    # Daily data retention
    prune = { args = ["php", "artisan", "model:prune"], cron = "30 2 * * *" }
  }
}

resource "azurerm_container_app_job" "core" {
  for_each = local.core_jobs

  name                         = each.key
  location                     = azurerm_resource_group.main.location
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 900
  replica_retry_limit          = 1
  tags                         = local.tags

  dynamic "manual_trigger_config" {
    for_each = each.value.cron == null ? [1] : []
    content {
      parallelism              = 1
      replica_completion_count = 1
    }
  }

  dynamic "schedule_trigger_config" {
    for_each = each.value.cron == null ? [] : [each.value.cron]
    content {
      cron_expression          = schedule_trigger_config.value
      parallelism              = 1
      replica_completion_count = 1
    }
  }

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

  template {
    container {
      name   = "core-${each.key}"
      image  = local.images.core
      cpu    = 0.5
      memory = "1Gi"
      # `args` replaces CMD only, so the image's entrypoint still warms Laravel's caches first.
      args = each.value.args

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
    }
  }
}
