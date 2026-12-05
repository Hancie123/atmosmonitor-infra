# Azure Service Bus. The Basic tier (queues only) is enough and is the cheapest option.
resource "azurerm_servicebus_namespace" "main" {
  name                = "sb-${local.name}-${random_string.suffix.result}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "Basic"
  minimum_tls_version = "1.2"
  tags                = local.tags
}

resource "azurerm_servicebus_queue" "queue" {
  for_each = toset(["telemetry", "alerts"])

  name         = each.key
  namespace_id = azurerm_servicebus_namespace.main.id

  # After 5 failed deliveries a message moves to the built-in dead-letter sub-queue.
  max_delivery_count                   = 5
  lock_duration                        = "PT1M"
  default_message_ttl                  = "P7D"
  dead_lettering_on_message_expiration = true
}

# KEDA reads queue length with this rule to autoscale the processor. The services themselves
# authenticate with managed identity instead.
resource "azurerm_servicebus_namespace_authorization_rule" "keda" {
  name         = "keda-scaler"
  namespace_id = azurerm_servicebus_namespace.main.id
  listen       = true
  send         = true
  manage       = true
}

# ---------------------------------------------------------------------------
# Passwordless, least-privilege access: one managed identity per service, with
# data-plane roles scoped to exactly the queues it uses.
# ---------------------------------------------------------------------------

resource "azurerm_user_assigned_identity" "service" {
  for_each = toset(["ingestion", "processor", "alerts"])

  name                = "id-${local.name}-${each.key}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

locals {
  queue_roles = {
    ingestion-send-telemetry = { identity = "ingestion", queue = "telemetry", role = "Azure Service Bus Data Sender" }
    processor-recv-telemetry = { identity = "processor", queue = "telemetry", role = "Azure Service Bus Data Receiver" }
    processor-send-alerts    = { identity = "processor", queue = "alerts", role = "Azure Service Bus Data Sender" }
    alerts-recv-alerts       = { identity = "alerts", queue = "alerts", role = "Azure Service Bus Data Receiver" }
  }
}

resource "azurerm_role_assignment" "queues" {
  for_each = local.queue_roles

  scope                = azurerm_servicebus_queue.queue[each.value.queue].id
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.service[each.value.identity].principal_id
  principal_type       = "ServicePrincipal"
}
