output "stream_name" {
  description = "Nombre del Kinesis Data Stream (lo usan los productores)."
  value       = aws_kinesis_stream.this.name
}

output "stream_arn" {
  description = "ARN del Kinesis Data Stream, para políticas de consumidores futuros (ej. Flink)."
  value       = aws_kinesis_stream.this.arn
}

output "stream_kms_key_arn" {
  description = "ARN de la clave KMS que cifra el stream (los consumidores necesitan kms:Decrypt sobre ella)."
  value       = aws_kms_key.stream.arn
}

output "firehose_name" {
  description = "Nombre del delivery stream de Firehose."
  value       = aws_kinesis_firehose_delivery_stream.this.name
}

output "firehose_role_arn" {
  description = "ARN del rol que usa Firehose."
  value       = aws_iam_role.firehose.arn
}

output "s3_prefix" {
  description = "Carpeta del data lake donde Firehose escribe."
  value       = var.s3_prefix
}

output "alarm_names" {
  description = "Nombres de las alarmas de throttling de lectura y escritura."
  value       = [for a in aws_cloudwatch_metric_alarm.throughput_exceeded : a.alarm_name]
}
