# The Application Load Balancer is the API gateway on AWS. Path-based rules do what
# the nginx gateway does locally and on Azure:
#   /api/internal/*                       → 404 (never public)
#   /api/v1/telemetry, /api/v1/device     → ingestion
#   /api/*, /sanctum/*, /up, /health      → core (Laravel backend)
#   everything else                       → frontend (React SPA)

locals {
  https = var.certificate_arn != ""
}

resource "aws_lb" "main" {
  name               = "${local.name}-alb"
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = aws_subnet.public[*].id
  idle_timeout       = 60
}

resource "aws_lb_target_group" "core" {
  name                 = "${local.name}-core"
  port                 = 8080
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30

  health_check {
    path                = "/up"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group" "frontend" {
  name                 = "${local.name}-frontend"
  port                 = 8080
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 15

  health_check {
    path                = "/healthz"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_target_group" "ingestion" {
  name                 = "${local.name}-ingestion"
  port                 = 3000
  protocol             = "HTTP"
  target_type          = "ip"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 15

  health_check {
    path                = "/health"
    matcher             = "200"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.main.arn
  port              = 80
  protocol          = "HTTP"

  dynamic "default_action" {
    for_each = local.https ? [1] : []
    content {
      type = "redirect"
      redirect {
        port        = "443"
        protocol    = "HTTPS"
        status_code = "HTTP_301"
      }
    }
  }

  dynamic "default_action" {
    for_each = local.https ? [] : [1]
    content {
      type             = "forward"
      target_group_arn = aws_lb_target_group.frontend.arn
    }
  }
}

resource "aws_lb_listener" "https" {
  count = local.https ? 1 : 0

  load_balancer_arn = aws_lb.main.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS13-1-2-2021-06"
  certificate_arn   = var.certificate_arn

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.frontend.arn
  }
}

locals {
  routing_listener_arn = local.https ? aws_lb_listener.https[0].arn : aws_lb_listener.http.arn
}

resource "aws_lb_listener_rule" "block_internal" {
  listener_arn = local.routing_listener_arn
  priority     = 10

  condition {
    path_pattern {
      values = ["/api/internal/*"]
    }
  }

  action {
    type = "fixed-response"
    fixed_response {
      content_type = "application/json"
      message_body = "{\"message\":\"Not Found\"}"
      status_code  = "404"
    }
  }
}

resource "aws_lb_listener_rule" "device_api" {
  listener_arn = local.routing_listener_arn
  priority     = 20

  condition {
    path_pattern {
      values = ["/api/v1/telemetry", "/api/v1/device"]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.ingestion.arn
  }
}

resource "aws_lb_listener_rule" "backend" {
  listener_arn = local.routing_listener_arn
  priority     = 30

  condition {
    path_pattern {
      values = ["/api/*", "/sanctum/*", "/up", "/health"]
    }
  }

  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.core.arn
  }
}
