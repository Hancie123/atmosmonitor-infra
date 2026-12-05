data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# ---------------------------------------------------------------------------
# Execution role: used by the ECS agent to pull images, write logs and read secrets.
# ---------------------------------------------------------------------------

resource "aws_iam_role" "execution" {
  name               = "${local.name}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

resource "aws_iam_role_policy_attachment" "execution_managed" {
  role       = aws_iam_role.execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

data "aws_iam_policy_document" "execution_secrets" {
  statement {
    actions   = ["secretsmanager:GetSecretValue"]
    resources = concat([aws_secretsmanager_secret.app.arn], aws_secretsmanager_secret.registry[*].arn)
  }
}

resource "aws_iam_role_policy" "execution_secrets" {
  name   = "read-app-secrets"
  role   = aws_iam_role.execution.id
  policy = data.aws_iam_policy_document.execution_secrets.json
}

# ---------------------------------------------------------------------------
# Task roles: what the application code itself may do (least privilege per service).
# ---------------------------------------------------------------------------

locals {
  queue_arn = { for k, q in aws_sqs_queue.queue : k => q.arn }
  dlq_arn   = { for k, q in aws_sqs_queue.dlq : k => q.arn }

  consume_actions = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:ChangeMessageVisibility", "sqs:GetQueueUrl", "sqs:GetQueueAttributes"]
  publish_actions = ["sqs:SendMessage", "sqs:GetQueueUrl"]

  task_policies = {
    frontend = []
    core     = []
    ingestion = [
      { actions = local.publish_actions, resources = [local.queue_arn.telemetry] },
    ]
    processor = [
      { actions = local.consume_actions, resources = [local.queue_arn.telemetry] },
      { actions = local.publish_actions, resources = [local.queue_arn.alerts, local.dlq_arn.telemetry] },
    ]
    alerts = [
      { actions = local.consume_actions, resources = [local.queue_arn.alerts] },
      { actions = local.publish_actions, resources = [local.dlq_arn.alerts] },
    ]
  }
}

resource "aws_iam_role" "task" {
  for_each = local.task_policies

  name               = "${local.name}-${each.key}-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

data "aws_iam_policy_document" "task" {
  for_each = local.task_policies

  # ECS Exec (`aws ecs execute-command`) for debugging and one-off artisan commands.
  statement {
    actions   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel", "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
    resources = ["*"]
  }

  dynamic "statement" {
    for_each = each.value
    content {
      actions   = statement.value.actions
      resources = statement.value.resources
    }
  }
}

resource "aws_iam_role_policy" "task" {
  for_each = local.task_policies

  name   = "${each.key}-permissions"
  role   = aws_iam_role.task[each.key].id
  policy = data.aws_iam_policy_document.task[each.key].json
}
