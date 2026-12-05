locals {
  public_url = var.public_url != "" ? var.public_url : "${local.https ? "https" : "http"}://${aws_lb.main.dns_name}"

  secret = { for key in ["APP_KEY", "DB_PASSWORD", "ATMOS_INTERNAL_TOKEN", "ALERT_WEBHOOK_URL"] : key => "${aws_secretsmanager_secret.app.arn}:${key}::" }

  rds_ca = "/etc/ssl/certs/rds-global-bundle.pem"

  broker_env = {
    BROKER_DRIVER   = "sqs"
    AWS_REGION      = var.region
    QUEUE_TELEMETRY = aws_sqs_queue.queue["telemetry"].name
    QUEUE_ALERTS    = aws_sqs_queue.queue["alerts"].name
    SQS_DLQ_SUFFIX  = "-dlq"
    CORE_URL        = "http://core:8080"
  }

  core_env = {
    APP_NAME             = "AtmosMonitor"
    APP_ENV              = "production"
    APP_DEBUG            = "false"
    APP_URL              = local.public_url
    LOG_CHANNEL          = "stderr"
    LOG_LEVEL            = "info"
    DB_CONNECTION        = "mysql"
    DB_HOST              = aws_db_instance.main.address
    DB_PORT              = tostring(aws_db_instance.main.port)
    DB_DATABASE          = aws_db_instance.main.db_name
    DB_USERNAME          = aws_db_instance.main.username
    MYSQL_ATTR_SSL_CA    = local.rds_ca
    SESSION_DRIVER       = "database"
    CACHE_STORE          = "database"
    QUEUE_CONNECTION     = "database"
    INERTIA_SSR_ENABLED  = "false"
    RUN_MIGRATIONS       = "false"
    ATMOS_ALERTS_URL     = "http://alerts:3002"
    ATMOS_ALERTS_TIMEOUT = "2"
  }

  node_health = "node -e \"fetch('http://127.0.0.1:'+process.env.PORT+'/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))\""

  services = {
    frontend = {
      image         = "${var.image_registry}/atmos-frontend:${var.image_tag}"
      cpu           = 256
      memory        = 512
      port          = 8080
      env           = {}
      secrets       = {}
      health        = "wget -qO- http://127.0.0.1:8080/healthz || exit 1"
      discoverable  = false
      target_group  = aws_lb_target_group.frontend.arn
      desired_count = 1
    }
    core = {
      image         = "${var.image_registry}/atmosmonitor:${var.image_tag}"
      cpu           = 512
      memory        = 1024
      port          = 8080
      env           = local.core_env
      secrets       = { APP_KEY = local.secret.APP_KEY, DB_PASSWORD = local.secret.DB_PASSWORD, ATMOS_INTERNAL_TOKEN = local.secret.ATMOS_INTERNAL_TOKEN }
      health        = "curl -fsS http://127.0.0.1:8080/up || exit 1"
      discoverable  = true
      target_group  = aws_lb_target_group.core.arn
      desired_count = 1
    }
    ingestion = {
      image         = "${var.image_registry}/atmos-ingestion:${var.image_tag}"
      cpu           = 256
      memory        = 512
      port          = 3000
      env           = merge(local.broker_env, { PORT = "3000", DEVICE_RATE_LIMIT = "30" })
      secrets       = { ATMOS_INTERNAL_TOKEN = local.secret.ATMOS_INTERNAL_TOKEN }
      health        = local.node_health
      discoverable  = false
      target_group  = aws_lb_target_group.ingestion.arn
      desired_count = 1
    }
    processor = {
      image         = "${var.image_registry}/atmos-processor:${var.image_tag}"
      cpu           = 256
      memory        = 512
      port          = 3001
      env           = merge(local.broker_env, { PORT = "3001", PROCESSOR_CONCURRENCY = "10", ALERT_AQI_THRESHOLD = tostring(var.alert_aqi_threshold) })
      secrets       = { ATMOS_INTERNAL_TOKEN = local.secret.ATMOS_INTERNAL_TOKEN }
      health        = local.node_health
      discoverable  = false
      target_group  = null
      desired_count = 1
    }
    alerts = {
      image  = "${var.image_registry}/atmos-alerts:${var.image_tag}"
      cpu    = 256
      memory = 512
      port   = 3002
      env = merge(local.broker_env, {
        PORT                   = "3002"
        ALERTS_DB_HOST         = aws_db_instance.main.address
        ALERTS_DB_PORT         = tostring(aws_db_instance.main.port)
        ALERTS_DB_DATABASE     = "alerts"
        ALERTS_DB_USERNAME     = aws_db_instance.main.username
        ALERTS_DB_SSL_CA       = local.rds_ca
        ALERTS_DB_CREATE       = "true"
        ALERT_COOLDOWN_MINUTES = "60"
      })
      secrets       = { ALERTS_DB_PASSWORD = local.secret.DB_PASSWORD, ALERT_WEBHOOK_URL = local.secret.ALERT_WEBHOOK_URL }
      health        = local.node_health
      discoverable  = true
      target_group  = null
      desired_count = 1
    }
  }

  repository_credentials = var.registry_username != "" ? { repositoryCredentials = { credentialsParameter = aws_secretsmanager_secret.registry[0].arn } } : {}
}

resource "aws_cloudwatch_log_group" "services" {
  name              = "/ecs/${local.name}"
  retention_in_days = 14
}

resource "aws_ecs_cluster" "main" {
  name = local.name

  setting {
    name  = "containerInsights"
    value = var.enable_container_insights ? "enabled" : "disabled"
  }
}

# Service Connect gives every service a stable name (core:8080, alerts:3002) with
# client-side load balancing, retries and connection metrics. It is the AWS equivalent of
# Container Apps' built-in service discovery.
resource "aws_service_discovery_http_namespace" "main" {
  name        = "${local.name}.local"
  description = "Service Connect namespace for AtmosMonitor"
}

resource "aws_ecs_task_definition" "service" {
  for_each = local.services

  family                   = "${local.name}-${each.key}"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = each.value.cpu
  memory                   = each.value.memory
  execution_role_arn       = aws_iam_role.execution.arn
  task_role_arn            = aws_iam_role.task[each.key].arn

  runtime_platform {
    operating_system_family = "LINUX"
    cpu_architecture        = "X86_64"
  }

  container_definitions = jsonencode([merge({
    name      = each.key
    image     = each.value.image
    essential = true

    portMappings = [{
      name          = "http"
      containerPort = each.value.port
      protocol      = "tcp"
      appProtocol   = "http"
    }]

    environment = [for name, value in each.value.env : { name = name, value = value }]
    secrets     = [for name, arn in each.value.secrets : { name = name, valueFrom = arn }]

    healthCheck = {
      command     = ["CMD-SHELL", each.value.health]
      interval    = 30
      timeout     = 5
      retries     = 3
      startPeriod = 30
    }

    linuxParameters = { initProcessEnabled = true }

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        awslogs-group         = aws_cloudwatch_log_group.services.name
        awslogs-region        = var.region
        awslogs-stream-prefix = each.key
      }
    }
  }, local.repository_credentials)])
}

resource "aws_ecs_service" "service" {
  for_each = local.services

  name                   = each.key
  cluster                = aws_ecs_cluster.main.id
  task_definition        = aws_ecs_task_definition.service[each.key].arn
  desired_count          = each.value.desired_count
  launch_type            = "FARGATE"
  enable_execute_command = true

  health_check_grace_period_seconds = each.value.target_group != null ? 60 : null

  network_configuration {
    subnets          = aws_subnet.public[*].id
    security_groups  = [aws_security_group.services.id]
    assign_public_ip = true
  }

  dynamic "load_balancer" {
    for_each = each.value.target_group != null ? [each.value.target_group] : []
    content {
      target_group_arn = load_balancer.value
      container_name   = each.key
      container_port   = each.value.port
    }
  }

  service_connect_configuration {
    enabled   = true
    namespace = aws_service_discovery_http_namespace.main.arn

    dynamic "service" {
      for_each = each.value.discoverable ? [1] : []
      content {
        port_name      = "http"
        discovery_name = each.key

        client_alias {
          port     = each.value.port
          dns_name = each.key
        }
      }
    }
  }

  deployment_circuit_breaker {
    enable   = true
    rollback = true
  }

  lifecycle {
    # Autoscaling owns the task count after creation.
    ignore_changes = [desired_count]
  }

  depends_on = [aws_lb_listener.http, aws_iam_role_policy.execution_secrets]
}
