output "public_url" {
  description = "Public HTTPS endpoint (gateway). Point ESP32 firmware and k6 here."
  value       = local.public_url
}

output "resource_group" {
  value = azurerm_resource_group.main.name
}

output "container_app_environment" {
  value = azurerm_container_app_environment.main.name
}

output "mysql_fqdn" {
  description = "Private DNS name of the MySQL server (reachable only from inside the VNet)."
  value       = azurerm_mysql_flexible_server.main.fqdn
}

output "servicebus_namespace" {
  value = azurerm_servicebus_namespace.main.name
}

output "migrate_command" {
  description = "Run database migrations (once after each deploy)."
  value       = "az containerapp job start --name migrate --resource-group ${azurerm_resource_group.main.name}"
}

output "create_admin_command" {
  description = "Create the first admin account inside the running core app."
  value       = "az containerapp exec --name core --resource-group ${azurerm_resource_group.main.name} --command \"php artisan atmos:admin you@example.com --name=Admin\""
}
