output "vpc_id" {
  description = "VPC ID for the data stack."
  value       = module.vpc.vpc_id
}

output "vpc_cidr" {
  description = "CIDR block for the data stack VPC."
  value       = module.vpc.vpc_cidr_block
}

output "public_subnet_ids" {
  description = "Public subnet IDs for the data stack VPC."
  value       = module.vpc.public_subnets
}

output "private_subnet_ids" {
  description = "Private subnet IDs for the data stack VPC."
  value       = module.vpc.private_subnets
}

output "db_endpoint" {
  description = "RDS endpoint address."
  value       = local.db_endpoint
  sensitive   = true
}

output "db_connection_string" {
  description = "PostgreSQL connection string."
  value       = local.db_connection_string
  sensitive   = true
}
