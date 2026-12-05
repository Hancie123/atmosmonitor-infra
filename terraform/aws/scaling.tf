# Autoscaling. Each service scales on the signal that actually measures its load:
#   ingestion → requests per task (ALB), core → CPU, processor → SQS backlog

resource "aws_appautoscaling_target" "service" {
  for_each = {
    core      = { min = 1, max = 4 }
    ingestion = { min = 1, max = var.ingestion_max_tasks }
    processor = { min = 1, max = var.processor_max_tasks }
  }

  service_namespace  = "ecs"
  resource_id        = "service/${aws_ecs_cluster.main.name}/${aws_ecs_service.service[each.key].name}"
  scalable_dimension = "ecs:service:DesiredCount"
  min_capacity       = each.value.min
  max_capacity       = each.value.max
}

resource "aws_appautoscaling_policy" "ingestion_requests" {
  name               = "${local.name}-ingestion-requests"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.service["ingestion"].service_namespace
  resource_id        = aws_appautoscaling_target.service["ingestion"].resource_id
  scalable_dimension = aws_appautoscaling_target.service["ingestion"].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = 1000 # requests per task per minute
    scale_in_cooldown  = 120
    scale_out_cooldown = 30

    predefined_metric_specification {
      predefined_metric_type = "ALBRequestCountPerTarget"
      resource_label         = "${aws_lb.main.arn_suffix}/${aws_lb_target_group.ingestion.arn_suffix}"
    }
  }
}

resource "aws_appautoscaling_policy" "core_cpu" {
  name               = "${local.name}-core-cpu"
  policy_type        = "TargetTrackingScaling"
  service_namespace  = aws_appautoscaling_target.service["core"].service_namespace
  resource_id        = aws_appautoscaling_target.service["core"].resource_id
  scalable_dimension = aws_appautoscaling_target.service["core"].scalable_dimension

  target_tracking_scaling_policy_configuration {
    target_value       = 60
    scale_in_cooldown  = 180
    scale_out_cooldown = 60

    predefined_metric_specification {
      predefined_metric_type = "ECSServiceAverageCPUUtilization"
    }
  }
}

# Processor: step scaling on queue depth (backlog). Add capacity fast, remove it slowly.
resource "aws_appautoscaling_policy" "processor_out" {
  name               = "${local.name}-processor-scale-out"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.service["processor"].service_namespace
  resource_id        = aws_appautoscaling_target.service["processor"].resource_id
  scalable_dimension = aws_appautoscaling_target.service["processor"].scalable_dimension

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 60
    metric_aggregation_type = "Maximum"

    step_adjustment {
      metric_interval_lower_bound = 0
      metric_interval_upper_bound = var.processor_scale_out_backlog * 5
      scaling_adjustment          = 1
    }

    step_adjustment {
      metric_interval_lower_bound = var.processor_scale_out_backlog * 5
      scaling_adjustment          = 3
    }
  }
}

resource "aws_appautoscaling_policy" "processor_in" {
  name               = "${local.name}-processor-scale-in"
  policy_type        = "StepScaling"
  service_namespace  = aws_appautoscaling_target.service["processor"].service_namespace
  resource_id        = aws_appautoscaling_target.service["processor"].resource_id
  scalable_dimension = aws_appautoscaling_target.service["processor"].scalable_dimension

  step_scaling_policy_configuration {
    adjustment_type         = "ChangeInCapacity"
    cooldown                = 300
    metric_aggregation_type = "Maximum"

    step_adjustment {
      metric_interval_upper_bound = 0
      scaling_adjustment          = -1
    }
  }
}

resource "aws_cloudwatch_metric_alarm" "telemetry_backlog_high" {
  alarm_name          = "${local.name}-telemetry-backlog-high"
  alarm_description   = "Telemetry queue is building up: add processor tasks"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.queue["telemetry"].name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 1
  threshold           = var.processor_scale_out_backlog
  comparison_operator = "GreaterThanOrEqualToThreshold"
  alarm_actions       = [aws_appautoscaling_policy.processor_out.arn]
}

resource "aws_cloudwatch_metric_alarm" "telemetry_backlog_low" {
  alarm_name          = "${local.name}-telemetry-backlog-low"
  alarm_description   = "Telemetry queue drained: remove processor tasks"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.queue["telemetry"].name }
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 10
  comparison_operator = "LessThanOrEqualToThreshold"
  alarm_actions       = [aws_appautoscaling_policy.processor_in.arn]
}

# Operational alarm: anything in a DLQ needs a human.
resource "aws_cloudwatch_metric_alarm" "dlq_not_empty" {
  for_each = aws_sqs_queue.dlq

  alarm_name          = "${each.value.name}-not-empty"
  alarm_description   = "Messages were dead-lettered on ${each.value.name}"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = each.value.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
}
