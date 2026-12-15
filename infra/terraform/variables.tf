variable "prefix" {
  description = "Short name used in every resource name"
  type        = string
  default     = "healthdb"
}

variable "location" {
  type    = string
  default = "eastus2"
}

variable "dr_location" {
  description = "Paired region for the failover group (only used when enable_failover_group = true)"
  type        = string
  default     = "centralus"
}

variable "sql_admin_group_object_id" {
  description = "Object ID of the Entra ID group that administers the SQL server (no SQL logins are created)"
  type        = string
}

variable "sql_admin_group_name" {
  type    = string
  default = "sg-healthdb-sql-admins"
}

variable "sku_name" {
  description = "Serverless General Purpose by default so the demo costs cents when idle"
  type        = string
  default     = "GP_S_Gen5_1"
}

variable "auto_pause_delay_minutes" {
  type    = number
  default = 60
}

variable "enable_failover_group" {
  description = "Creates a geo-secondary + failover group. Doubles compute cost - off for the demo."
  type        = bool
  default     = false
}

variable "monthly_budget_usd" {
  type    = number
  default = 20
}

variable "budget_alert_email" {
  type = string
}

variable "tags" {
  type = map(string)
  default = {
    project     = "healthdb-azure-modernization"
    environment = "demo"
    data_class  = "synthetic-phi"
  }
}
