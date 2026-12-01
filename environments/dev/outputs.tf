output "vpc_id" {
  description = "ID de la VPC privada del entorno."
  value       = module.network.vpc_id
}

output "private_subnet_ids" {
  description = "IDs de las subredes privadas (una por zona de disponibilidad)."
  value       = module.network.private_subnet_ids
}

output "s3_vpc_endpoint_id" {
  description = "ID del S3 Gateway Endpoint asociado a las tablas de rutas privadas."
  value       = module.network.s3_vpc_endpoint_id
}

output "processing_role_arn" {
  description = "ARN del rol de procesamiento (Lambda/Flink)."
  value       = module.identity.processing_role_arn
}

output "audit_role_arn" {
  description = "ARN del rol de plano de control de solo lectura (auditoría)."
  value       = module.identity.audit_role_arn
}

output "data_lake_bucket_name" {
  description = "Nombre del bucket del data lake."
  value       = aws_s3_bucket.data_lake.bucket
}

output "kinesis_stream_name" {
  description = "Nombre del Kinesis Data Stream de ingesta (lo usa scripts/producer.py)."
  value       = module.kinesis.stream_name
}

output "kinesis_stream_arn" {
  description = "ARN del Kinesis Data Stream de ingesta."
  value       = module.kinesis.stream_arn
}

output "firehose_name" {
  description = "Nombre del delivery stream de Firehose que entrega en el data lake."
  value       = module.kinesis.firehose_name
}

output "kinesis_alarm_names" {
  description = "Alarmas de CloudWatch de throttling de lectura y escritura del stream."
  value       = module.kinesis.alarm_names
}

output "data_lake_bucket_arn" {
  description = "ARN del bucket del data lake, para referenciarlo en políticas sin hardcodearlo."
  value       = aws_s3_bucket.data_lake.arn
}
