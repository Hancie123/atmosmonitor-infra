output "public_url" {
  description = "Public endpoint (ALB). Point ESP32 firmware and k6 here."
  value       = local.public_url
}

output "cluster" {
  value = aws_ecs_cluster.main.name
}

output "rds_endpoint" {
  description = "Private RDS endpoint (reachable only from inside the VPC)."
  value       = aws_db_instance.main.address
}

output "queues" {
  value = { for k, q in aws_sqs_queue.queue : k => q.url }
}

locals {
  run_task_network = "awsvpcConfiguration={subnets=[${join(",", aws_subnet.public[*].id)}],securityGroups=[${aws_security_group.services.id}],assignPublicIp=ENABLED}"
}

output "migrate_command" {
  description = "Run database migrations as a one-off task (once after each deploy)."
  value       = "aws ecs run-task --region ${var.region} --cluster ${aws_ecs_cluster.main.name} --launch-type FARGATE --task-definition ${aws_ecs_task_definition.service["core"].family} --network-configuration \"${local.run_task_network}\" --overrides '{\"containerOverrides\":[{\"name\":\"core\",\"command\":[\"php\",\"artisan\",\"migrate\",\"--force\"]}]}'"
}

output "run_task_network_configuration" {
  description = "Network configuration for `aws ecs run-task` (used by the deploy workflow)."
  value       = local.run_task_network
}

output "core_task_family" {
  value = aws_ecs_task_definition.service["core"].family
}

output "create_admin_command" {
  description = "Create the first admin inside a running core task (ECS Exec; needs the Session Manager plugin)."
  value       = "aws ecs execute-command --region ${var.region} --cluster ${aws_ecs_cluster.main.name} --task <core-task-id> --container core --interactive --command \"php artisan atmos:admin you@example.com --name=Admin\""
}
