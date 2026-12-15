output "sql_server_fqdn" {
  description = "Resolves to the private endpoint IP from inside the VNet only"
  value       = azurerm_mssql_server.primary.fully_qualified_domain_name
}

output "database_name" {
  value = azurerm_mssql_database.clinical.name
}

output "failover_group_listener" {
  description = "Use this in connection strings when the failover group is enabled so apps follow a failover"
  value       = var.enable_failover_group ? "${azurerm_mssql_failover_group.fog[0].name}.database.windows.net" : null
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.law.workspace_id
}
