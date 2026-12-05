variable "region" {
  description = "AWS region."
  type        = string
  default     = "eu-west-1"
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

variable "certificate_arn" {
  description = "Optional ACM certificate ARN. When set, the ALB serves HTTPS and redirects HTTP."
  type        = string
  default     = ""
}

variable "public_url" {
  description = "Public base URL (e.g. https://atmos.example.com). Defaults to the ALB DNS name."
  type        = string
  default     = ""
}

variable "db_instance_class" {
  description = "RDS instance class. db.t4g.micro is free-tier eligible."
  type        = string
  default     = "db.t4g.micro"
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

variable "ingestion_max_tasks" {
  type    = number
  default = 10
}

variable "processor_max_tasks" {
  type    = number
  default = 10
}

variable "processor_scale_out_backlog" {
  description = "Telemetry queue depth that triggers adding processor tasks."
  type        = number
  default     = 100
}

variable "enable_container_insights" {
  description = "ECS Container Insights (extra CloudWatch metrics, small additional cost)."
  type        = bool
  default     = false
}

variable "destroy_without_snapshot" {
  description = "Skip the final RDS snapshot and Secrets Manager recovery window (handy for coursework teardown)."
  type        = bool
  default     = true
}
