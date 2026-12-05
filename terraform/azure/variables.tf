variable "subscription_id" {
  description = "Azure subscription ID to deploy into."
  type        = string
}

variable "location" {
  description = "Azure region. Pick one where Container Apps and MySQL Flexible Server are allowed for your subscription (Azure for Students restricts regions)."
  type        = string
  default     = "westeurope"
}

variable "project" {
  description = "Short project name used in resource names."
  type        = string
  default     = "atmos"
}

variable "environment" {
  description = "Environment name (dev, staging, prod)."
  type        = string
  default     = "dev"
}

variable "image_registry" {
  description = "Registry and namespace holding the images, e.g. ghcr.io/<github-owner>."
  type        = string
}

variable "image_tag" {
  description = "Image tag to deploy (CI pushes sha-<commit> and latest)."
  type        = string
  default     = "latest"
}

variable "registry_username" {
  description = "Registry username. Leave empty when the GHCR packages are public."
  type        = string
  default     = ""
}

variable "registry_password" {
  description = "Registry token with read:packages. Leave empty when the packages are public."
  type        = string
  default     = ""
  sensitive   = true
}

variable "mysql_sku" {
  description = "MySQL Flexible Server SKU. B_Standard_B1ms is the cheapest burstable tier."
  type        = string
  default     = "B_Standard_B1ms"
}

variable "mysql_version" {
  description = "MySQL server version."
  type        = string
  default     = "8.0.21"
}

variable "alert_webhook_url" {
  description = "Optional incoming-webhook URL (Slack/Teams/Discord) for AQI alerts."
  type        = string
  default     = ""
  sensitive   = true
}

variable "alert_aqi_threshold" {
  description = "AQI at or above which the processor raises an alert."
  type        = number
  default     = 101
}

variable "ingestion_max_replicas" {
  description = "Upper bound for the ingestion service's HTTP autoscaling."
  type        = number
  default     = 10
}

variable "processor_max_replicas" {
  description = "Upper bound for the processor's queue-driven (KEDA) autoscaling."
  type        = number
  default     = 10
}

variable "processor_queue_messages_per_replica" {
  description = "KEDA target: queued messages per processor replica before scaling out."
  type        = number
  default     = 50
}
