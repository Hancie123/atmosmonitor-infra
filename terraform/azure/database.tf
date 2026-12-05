resource "random_password" "mysql_admin" {
  length           = 32
  special          = true
  override_special = "-_=+.!"
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 1
}

# One server, two databases: each service owns its own schema (database-per-service).
# Both services use the admin login to keep provisioning in Terraform; in production you
# would create a least-privilege user per database (see README, "Security notes").
resource "azurerm_mysql_flexible_server" "main" {
  name                   = "mysql-${local.name}-${random_string.suffix.result}"
  location               = azurerm_resource_group.main.location
  resource_group_name    = azurerm_resource_group.main.name
  administrator_login    = "atmosadmin"
  administrator_password = random_password.mysql_admin.result
  sku_name               = var.mysql_sku
  version                = var.mysql_version
  backup_retention_days  = 7
  delegated_subnet_id    = azurerm_subnet.mysql.id
  private_dns_zone_id    = azurerm_private_dns_zone.mysql.id
  tags                   = local.tags

  storage {
    size_gb           = 20
    auto_grow_enabled = true
  }

  lifecycle {
    ignore_changes = [zone]
  }

  depends_on = [azurerm_private_dns_zone_virtual_network_link.mysql]
}

resource "azurerm_mysql_flexible_database" "core" {
  name                = "atmosmonitor"
  resource_group_name = azurerm_resource_group.main.name
  server_name         = azurerm_mysql_flexible_server.main.name
  charset             = "utf8mb4"
  collation           = "utf8mb4_unicode_ci"
}

resource "azurerm_mysql_flexible_database" "alerts" {
  name                = "alerts"
  resource_group_name = azurerm_resource_group.main.name
  server_name         = azurerm_mysql_flexible_server.main.name
  charset             = "utf8mb4"
  collation           = "utf8mb4_unicode_ci"
}
