# -----------------------------------------------------------------------------
# Módulo kinesis: ingesta en tiempo real.
#
#   productores --put_records--> Kinesis Data Stream (PROVISIONED, cifrado KMS)
#                                     |
#                                     v
#                         Kinesis Data Firehose --> S3 data lake (ingesta/...)
#
# Incluye el rol de Firehose (mínimo privilegio, sin "*"), sus logs en
# CloudWatch y alarmas de throttling de lectura y escritura del stream.
# -----------------------------------------------------------------------------

data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  stream_name   = "${var.name_prefix}-events"
  firehose_name = "${var.name_prefix}-ingesta-s3"
  account_id    = data.aws_caller_identity.current.account_id
  region        = data.aws_region.current.region

  # Carpeta hermana para los registros que Firehose no pudo entregar
  # (ej: ingesta/ -> ingesta-errores/), así no se mezclan con los datos buenos.
  error_prefix = "${trimsuffix(var.s3_prefix, "/")}-errores/"
}

# -----------------------------------------------------------------------------
# Cifrado: clave KMS propia para el stream
# -----------------------------------------------------------------------------

resource "aws_kms_key" "stream" {
  description             = "Cifrado en reposo del stream ${local.stream_name}"
  enable_key_rotation     = true
  deletion_window_in_days = 7

  tags = merge(var.tags, { Name = "${local.stream_name}-key" })
}

resource "aws_kms_alias" "stream" {
  name          = "alias/${local.stream_name}"
  target_key_id = aws_kms_key.stream.key_id
}

# -----------------------------------------------------------------------------
# Kinesis Data Stream
# -----------------------------------------------------------------------------

resource "aws_kinesis_stream" "this" {
  name             = local.stream_name
  shard_count      = var.shard_count
  retention_period = var.retention_hours

  # PROVISIONED: la capacidad la fija shard_count (1 MB/s de escritura por shard).
  stream_mode_details {
    stream_mode = "PROVISIONED"
  }

  encryption_type = "KMS"
  kms_key_id      = aws_kms_key.stream.arn

  tags = merge(var.tags, { Name = local.stream_name })
}

# -----------------------------------------------------------------------------
# Logs de Firehose en CloudWatch
# -----------------------------------------------------------------------------

resource "aws_cloudwatch_log_group" "firehose" {
  name              = "/aws/kinesisfirehose/${local.firehose_name}"
  retention_in_days = var.log_retention_days

  tags = var.tags
}

resource "aws_cloudwatch_log_stream" "firehose_s3" {
  name           = "S3Delivery"
  log_group_name = aws_cloudwatch_log_group.firehose.name
}

# -----------------------------------------------------------------------------
# Rol de Firehose: leer del stream, escribir en el data lake, escribir logs
# -----------------------------------------------------------------------------

data "aws_iam_policy_document" "firehose_trust" {
  statement {
    sid     = "AllowFirehoseToAssume"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["firehose.amazonaws.com"]
    }

    # Solo cuando Firehose actúa para esta cuenta (protección "confused deputy").
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "firehose" {
  name               = "${local.firehose_name}-role"
  description        = "Rol de Firehose: lee del stream ${local.stream_name} y escribe en el data lake"
  assume_role_policy = data.aws_iam_policy_document.firehose_trust.json

  tags = merge(var.tags, { Name = "${local.firehose_name}-role", Role = "firehose" })
}

data "aws_iam_policy_document" "firehose_permissions" {
  # Leer del stream de origen, solo este stream.
  statement {
    sid    = "ReadSourceStream"
    effect = "Allow"
    actions = [
      "kinesis:DescribeStream",
      "kinesis:DescribeStreamSummary",
      "kinesis:GetShardIterator",
      "kinesis:GetRecords",
      "kinesis:ListShards",
    ]
    resources = [aws_kinesis_stream.this.arn]
  }

  # Descifrar los registros del stream, solo a través de Kinesis.
  statement {
    sid       = "DecryptStreamRecords"
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.stream.arn]

    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["kinesis.${local.region}.amazonaws.com"]
    }
  }

  # Operaciones a nivel bucket que Firehose necesita para entregar.
  statement {
    sid    = "DataLakeBucketLevel"
    effect = "Allow"
    actions = [
      "s3:GetBucketLocation",
      "s3:ListBucket",
      "s3:ListBucketMultipartUploads",
    ]
    resources = [var.data_bucket_arn]
  }

  # Escribir objetos solo en la carpeta de ingesta y en la de errores.
  # El "*" final es el sufijo del prefijo: acota el permiso a esas carpetas.
  statement {
    sid    = "WriteIngestPrefixesOnly"
    effect = "Allow"
    actions = [
      "s3:PutObject",
      "s3:AbortMultipartUpload",
    ]
    resources = [
      "${var.data_bucket_arn}/${var.s3_prefix}*",
      "${var.data_bucket_arn}/${local.error_prefix}*",
    ]
  }

  # Publicar sus logs de entrega, solo en su log stream.
  statement {
    sid       = "WriteDeliveryLogs"
    effect    = "Allow"
    actions   = ["logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.firehose.arn}:log-stream:${aws_cloudwatch_log_stream.firehose_s3.name}"]
  }
}

resource "aws_iam_role_policy" "firehose" {
  name   = "${local.firehose_name}-policy"
  role   = aws_iam_role.firehose.id
  policy = data.aws_iam_policy_document.firehose_permissions.json
}

# -----------------------------------------------------------------------------
# Kinesis Data Firehose: stream -> S3 (capa Bronze)
# -----------------------------------------------------------------------------

resource "aws_kinesis_firehose_delivery_stream" "this" {
  name        = local.firehose_name
  destination = "extended_s3"

  kinesis_source_configuration {
    kinesis_stream_arn = aws_kinesis_stream.this.arn
    role_arn           = aws_iam_role.firehose.arn
  }

  extended_s3_configuration {
    role_arn   = aws_iam_role.firehose.arn
    bucket_arn = var.data_bucket_arn

    # Particionado por fecha de llegada, estilo Hive (year=/month=/...): después
    # se puede consultar por fecha sin leer todo el bucket.
    prefix              = "${var.s3_prefix}year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/hour=!{timestamp:HH}/"
    error_output_prefix = "${local.error_prefix}!{firehose:error-output-type}/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/"

    # Buffer agresivo para desarrollo: entrega a los 5 MB o a los 60 s.
    buffering_size     = var.firehose_buffer_size_mb
    buffering_interval = var.firehose_buffer_interval_seconds

    cloudwatch_logging_options {
      enabled         = true
      log_group_name  = aws_cloudwatch_log_group.firehose.name
      log_stream_name = aws_cloudwatch_log_stream.firehose_s3.name
    }
  }

  tags = merge(var.tags, { Name = local.firehose_name })

  # El rol tiene que tener sus permisos antes de que Firehose empiece a leer.
  depends_on = [aws_iam_role_policy.firehose]
}

# -----------------------------------------------------------------------------
# Observabilidad: alarmas de throttling del stream
# -----------------------------------------------------------------------------

locals {
  throughput_alarms = {
    read  = "ReadProvisionedThroughputExceeded"
    write = "WriteProvisionedThroughputExceeded"
  }
}

resource "aws_cloudwatch_metric_alarm" "throughput_exceeded" {
  for_each = local.throughput_alarms

  alarm_name        = "${local.stream_name}-${each.key}-throughput-exceeded"
  alarm_description = "Throttling de ${each.key} en ${local.stream_name}: se superó la capacidad de los shards (revisar hot shards o sumar shards)."

  namespace   = "AWS/Kinesis"
  metric_name = each.value
  dimensions = {
    StreamName = aws_kinesis_stream.this.name
  }

  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  comparison_operator = "GreaterThanThreshold"
  threshold           = 0
  treat_missing_data  = "notBreaching"

  tags = var.tags
}
