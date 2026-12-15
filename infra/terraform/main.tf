data "azurerm_client_config" "current" {}
data "azurerm_subscription" "current" {}

resource "azurerm_resource_group" "rg" {
  name     = "rg-${var.prefix}-${var.location}"
  location = var.location
  tags     = var.tags
}

resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  name = "${var.prefix}-${random_string.suffix.result}"
}

# --- Monitoring ---------------------------------------------------------------
resource "azurerm_log_analytics_workspace" "law" {
  name                = "log-${local.name}"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1
  tags                = var.tags
}

# --- Network: private-only access ---------------------------------------------
resource "azurerm_virtual_network" "vnet" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  address_space       = ["10.40.0.0/16"]
  tags                = var.tags
}

resource "azurerm_subnet" "app" {
  name                 = "snet-app"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = ["10.40.1.0/24"]
}

resource "azurerm_subnet" "data" {
  name                 = "snet-private-endpoints"
  resource_group_name  = azurerm_resource_group.rg.name
  virtual_network_name = azurerm_virtual_network.vnet.name
  address_prefixes     = ["10.40.2.0/24"]
}

resource "azurerm_private_dns_zone" "sql" {
  name                = "privatelink.database.windows.net"
  resource_group_name = azurerm_resource_group.rg.name
  tags                = var.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "sql" {
  name                  = "sql-dns-link"
  resource_group_name   = azurerm_resource_group.rg.name
  private_dns_zone_name = azurerm_private_dns_zone.sql.name
  virtual_network_id    = azurerm_virtual_network.vnet.id
}

# --- Key Vault (customer-managed TDE key) --------------------------------------
resource "azurerm_key_vault" "kv" {
  name                       = "kv-${local.name}"
  location                   = azurerm_resource_group.rg.location
  resource_group_name        = azurerm_resource_group.rg.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  purge_protection_enabled   = true # required for TDE with a customer-managed key
  soft_delete_retention_days = 7
  tags                       = var.tags
}

resource "azurerm_role_assignment" "deployer_kv_crypto" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_key" "tde" {
  name         = "tde-${var.prefix}"
  key_vault_id = azurerm_key_vault.kv.id
  key_type     = "RSA"
  key_size     = 3072
  key_opts     = ["wrapKey", "unwrapKey"]
  rotation_policy {
    automatic {
      time_before_expiry = "P30D"
    }
    expire_after         = "P1Y"
    notify_before_expiry = "P29D"
  }
  depends_on = [azurerm_role_assignment.deployer_kv_crypto]
}

# --- Azure SQL: Entra-only auth, no public access -------------------------------
resource "azurerm_mssql_server" "primary" {
  name                          = "sql-${local.name}"
  resource_group_name           = azurerm_resource_group.rg.name
  location                      = azurerm_resource_group.rg.location
  version                       = "12.0"
  minimum_tls_version           = "1.2"
  public_network_access_enabled = false

  azuread_administrator {
    login_username              = var.sql_admin_group_name
    object_id                   = var.sql_admin_group_object_id
    azuread_authentication_only = true # no SQL logins, no passwords
  }

  identity {
    type = "SystemAssigned"
  }

  tags = var.tags
}

resource "azurerm_role_assignment" "sql_kv_crypto_user" {
  scope                = azurerm_key_vault.kv.id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_mssql_server.primary.identity[0].principal_id
}

resource "azurerm_mssql_server_transparent_data_encryption" "tde" {
  server_id        = azurerm_mssql_server.primary.id
  key_vault_key_id = azurerm_key_vault_key.tde.id
  depends_on       = [azurerm_role_assignment.sql_kv_crypto_user]
}

resource "azurerm_mssql_database" "clinical" {
  name                        = "ClinicalDB"
  server_id                   = azurerm_mssql_server.primary.id
  sku_name                    = var.sku_name
  max_size_gb                 = 32
  min_capacity                = 0.5
  auto_pause_delay_in_minutes = var.auto_pause_delay_minutes
  zone_redundant              = false
  storage_account_type        = "Geo"

  short_term_retention_policy {
    retention_days           = 7
    backup_interval_in_hours = 12
  }

  long_term_retention_policy {
    weekly_retention  = "P4W"
    monthly_retention = "P12M"
  }

  tags = var.tags
}

resource "azurerm_private_endpoint" "sql" {
  name                = "pe-${local.name}-sql"
  location            = azurerm_resource_group.rg.location
  resource_group_name = azurerm_resource_group.rg.name
  subnet_id           = azurerm_subnet.data.id

  private_service_connection {
    name                           = "sql"
    private_connection_resource_id = azurerm_mssql_server.primary.id
    subresource_names              = ["sqlServer"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "sql"
    private_dns_zone_ids = [azurerm_private_dns_zone.sql.id]
  }

  tags = var.tags
}

# --- Auditing + threat protection ------------------------------------------------
resource "azurerm_mssql_server_extended_auditing_policy" "audit" {
  server_id              = azurerm_mssql_server.primary.id
  log_monitoring_enabled = true
}

resource "azurerm_monitor_diagnostic_setting" "sql_audit" {
  name                       = "audit-to-law"
  target_resource_id         = "${azurerm_mssql_server.primary.id}/databases/master"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.law.id
  enabled_log { category = "SQLSecurityAuditEvents" }
  depends_on = [azurerm_mssql_server_extended_auditing_policy.audit]
}

resource "azurerm_monitor_diagnostic_setting" "db_perf" {
  name                       = "perf-to-law"
  target_resource_id         = azurerm_mssql_database.clinical.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.law.id
  enabled_log { category = "QueryStoreRuntimeStatistics" }
  enabled_log { category = "Errors" }
  enabled_log { category = "Deadlocks" }
  enabled_log { category = "Blocks" }
  enabled_metric { category = "Basic" }
}

resource "azurerm_mssql_server_security_alert_policy" "defender" {
  resource_group_name = azurerm_resource_group.rg.name
  server_name         = azurerm_mssql_server.primary.name
  state               = "Enabled"
}

# --- Optional HA/DR: geo-secondary + failover group ------------------------------
resource "azurerm_mssql_server" "secondary" {
  count                         = var.enable_failover_group ? 1 : 0
  name                          = "sql-${local.name}-dr"
  resource_group_name           = azurerm_resource_group.rg.name
  location                      = var.dr_location
  version                       = "12.0"
  minimum_tls_version           = "1.2"
  public_network_access_enabled = false
  azuread_administrator {
    login_username              = var.sql_admin_group_name
    object_id                   = var.sql_admin_group_object_id
    azuread_authentication_only = true
  }
  tags = var.tags
}

resource "azurerm_mssql_failover_group" "fog" {
  count     = var.enable_failover_group ? 1 : 0
  name      = "fog-${local.name}"
  server_id = azurerm_mssql_server.primary.id
  databases = [azurerm_mssql_database.clinical.id]
  partner_server {
    id = azurerm_mssql_server.secondary[0].id
  }
  read_write_endpoint_failover_policy {
    mode          = "Automatic"
    grace_minutes = 60
  }
  readonly_endpoint_failover_policy_enabled = true
}

# --- Cost guardrail ---------------------------------------------------------------
resource "azurerm_consumption_budget_resource_group" "budget" {
  name              = "budget-${local.name}"
  resource_group_id = azurerm_resource_group.rg.id
  amount            = var.monthly_budget_usd
  time_grain        = "Monthly"
  time_period {
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", timestamp())
  }
  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThan"
    contact_emails = [var.budget_alert_email]
  }
  notification {
    enabled        = true
    threshold      = 100
    threshold_type = "Forecasted"
    operator       = "GreaterThan"
    contact_emails = [var.budget_alert_email]
  }
  lifecycle {
    ignore_changes = [time_period]
  }
}
