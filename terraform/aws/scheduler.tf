# EventBridge Scheduler runs core's periodic artisan commands as one-off Fargate tasks
# (the cloud-native replacement for a long-running `schedule:work` container).

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${local.name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

data "aws_iam_policy_document" "scheduler" {
  statement {
    actions   = ["ecs:RunTask"]
    resources = ["${aws_ecs_task_definition.service["core"].arn_without_revision}:*"]
  }

  statement {
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.execution.arn, aws_iam_role.task["core"].arn]
  }
}

resource "aws_iam_role_policy" "scheduler" {
  name   = "run-core-tasks"
  role   = aws_iam_role.scheduler.id
  policy = data.aws_iam_policy_document.scheduler.json
}

locals {
  schedules = {
    sync  = { expression = "cron(5 * * * ? *)", command = ["php", "artisan", "atmos:sync"] }
    prune = { expression = "cron(30 2 * * ? *)", command = ["php", "artisan", "model:prune"] }
  }
}

resource "aws_scheduler_schedule" "core" {
  for_each = local.schedules

  name                = "${local.name}-${each.key}"
  schedule_expression = each.value.expression

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_ecs_cluster.main.arn
    role_arn = aws_iam_role.scheduler.arn

    ecs_parameters {
      task_definition_arn = aws_ecs_task_definition.service["core"].arn_without_revision
      launch_type         = "FARGATE"

      network_configuration {
        subnets          = aws_subnet.public[*].id
        security_groups  = [aws_security_group.services.id]
        assign_public_ip = true
      }
    }

    # Overriding `command` replaces CMD only, so the image entrypoint still runs first.
    input = jsonencode({
      containerOverrides = [{ name = "core", command = each.value.command }]
    })

    retry_policy {
      maximum_retry_attempts = 1
    }
  }
}
