output "project_name" {
  description = "Value of the honua-server repository variable that turns the runners on."
  value       = one(aws_codebuild_project.runner[*].name)
}

output "connection_status" {
  description = "PENDING until a person authorises the connection, then AVAILABLE."
  value       = one(aws_codeconnections_connection.github[*].connection_status)
}
