locals {
  name = "${var.project}-${var.environment}"

  tags = {
    project     = "atmosmonitor"
    environment = var.environment
    managed-by  = "terraform"
  }

  images = {
    core      = "${var.image_registry}/atmosmonitor:${var.image_tag}"
    frontend  = "${var.image_registry}/atmos-frontend:${var.image_tag}"
    gateway   = "${var.image_registry}/atmos-gateway:${var.image_tag}"
    ingestion = "${var.image_registry}/atmos-ingestion:${var.image_tag}"
    processor = "${var.image_registry}/atmos-processor:${var.image_tag}"
    alerts    = "${var.image_registry}/atmos-alerts:${var.image_tag}"
  }

  private_registry = var.registry_username != ""
  registry_server  = split("/", var.image_registry)[0]
}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}

resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

# ---------------------------------------------------------------------------
# Network: Container Apps and MySQL share a private VNet; the database has no public endpoint.
# ---------------------------------------------------------------------------

resource "azurerm_virtual_network" "main" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  address_space       = ["10.20.0.0/16"]
  tags                = local.tags
}

resource "azurerm_subnet" "apps" {
  name                 = "snet-apps"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.0.0/23"]

  delegation {
    name = "container-apps"

    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "mysql" {
  name                 = "snet-mysql"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = ["10.20.4.0/24"]

  delegation {
    name = "mysql-flexible"

    service_delegation {
      name    = "Microsoft.DBforMySQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_private_dns_zone" "mysql" {
  name                = "${local.name}.private.mysql.database.azure.com"
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "mysql" {
  name                = "mysql-vnet-link"
  private_dns_zone_id = azurerm_private_dns_zone.mysql.id
  virtual_network_id  = azurerm_virtual_network.main.id
}
