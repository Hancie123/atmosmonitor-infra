resource "random_password" "db_master" {
  length           = 32
  special          = true
  override_special = "-_=+.!"
}

resource "random_id" "app_key" {
  byte_length = 32
}

resource "random_password" "internal_token" {
  length  = 48
  special = false
}

# ---------------------------------------------------------------------------
# RDS MySQL: one instance, two databases (atmosmonitor for core, alerts for the
# alerts service, which creates its own schema on first start).
# ---------------------------------------------------------------------------

resource "aws_db_subnet_group" "main" {
  name       = "${local.name}-db"
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_parameter_group" "mysql" {
  name   = "${local.name}-mysql84"
  family = "mysql8.4"

  # Reject unencrypted connections. Clients verify RDS with the bundled CA (see the Dockerfiles).
  parameter {
    name  = "require_secure_transport"
    value = "1"
  }
}

resource "aws_db_instance" "main" {
  identifier     = "${local.name}-mysql"
  engine         = "mysql"
  engine_version = "8.4"
  instance_class = var.db_instance_class

  allocated_storage     = 20
  max_allocated_storage = 50
  storage_type          = "gp3"
  storage_encrypted     = true

  db_name  = "atmosmonitor"
  username = "atmosadmin"
  password = random_password.db_master.result

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.database.id]
  parameter_group_name   = aws_db_parameter_group.mysql.name
  publicly_accessible    = false
  multi_az               = false

  backup_retention_period   = 1
  skip_final_snapshot       = var.destroy_without_snapshot
  final_snapshot_identifier = var.destroy_without_snapshot ? null : "${local.name}-final"
  deletion_protection       = !var.destroy_without_snapshot
  apply_immediately         = true
}

# ---------------------------------------------------------------------------
# Secrets Manager: injected into tasks at start-up by the ECS agent, never stored in task definitions.
# ---------------------------------------------------------------------------

resource "aws_secretsmanager_secret" "app" {
  name                    = "${local.name}/app"
  recovery_window_in_days = var.destroy_without_snapshot ? 0 : 7
}

resource "aws_secretsmanager_secret_version" "app" {
  secret_id = aws_secretsmanager_secret.app.id
  secret_string = jsonencode({
    APP_KEY              = "base64:${random_id.app_key.b64_std}"
    DB_PASSWORD          = random_password.db_master.result
    ATMOS_INTERNAL_TOKEN = random_password.internal_token.result
    ALERT_WEBHOOK_URL    = var.alert_webhook_url
  })
}

resource "aws_secretsmanager_secret" "registry" {
  count = var.registry_username != "" ? 1 : 0

  name                    = "${local.name}/registry"
  recovery_window_in_days = var.destroy_without_snapshot ? 0 : 7
}

resource "aws_secretsmanager_secret_version" "registry" {
  count = var.registry_username != "" ? 1 : 0

  secret_id     = aws_secretsmanager_secret.registry[0].id
  secret_string = jsonencode({ username = var.registry_username, password = var.registry_password })
}

# ---------------------------------------------------------------------------
# SQS with dead-letter queues. After maxReceiveCount failed receives a message moves to the DLQ.
# ---------------------------------------------------------------------------

resource "aws_sqs_queue" "dlq" {
  for_each = toset(["telemetry", "alerts"])

  name                      = "${local.name}-${each.key}-dlq"
  message_retention_seconds = 1209600 # 14 days, time to inspect and redrive
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "queue" {
  for_each = toset(["telemetry", "alerts"])

  name                       = "${local.name}-${each.key}"
  visibility_timeout_seconds = 60
  receive_wait_time_seconds  = 20
  message_retention_seconds  = 604800 # 7 days
  sqs_managed_sse_enabled    = true

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dlq[each.key].arn
    maxReceiveCount     = 5
  })
}

resource "aws_sqs_queue_redrive_allow_policy" "dlq" {
  for_each = toset(["telemetry", "alerts"])

  queue_url = aws_sqs_queue.dlq[each.key].id
  redrive_allow_policy = jsonencode({
    redrivePermission = "byQueue"
    sourceQueueArns   = [aws_sqs_queue.queue[each.key].arn]
  })
}
