variable "name_prefix" {
  description = "Prefijo de los nombres, con formato <proyecto>-<entorno> (ej: dataplat-dev). El nombre del stream sale de acá."
  type        = string

  validation {
    condition     = can(regex("^[a-z0-9-]{3,40}$", var.name_prefix))
    error_message = "name_prefix solo admite minúsculas, números y guiones (3 a 40 caracteres)."
  }
}

variable "data_bucket_arn" {
  description = "ARN del bucket del data lake donde Firehose entrega los datos crudos. Llega como output, nunca escrito a mano."
  type        = string

  validation {
    condition     = can(regex("^arn:[a-z-]+:s3:::[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$", var.data_bucket_arn))
    error_message = "data_bucket_arn debe ser el ARN de un bucket S3 (arn:aws:s3:::nombre-del-bucket)."
  }
}

variable "shard_count" {
  description = "Cantidad de shards del stream en modo PROVISIONED. Cada shard acepta 1 MB/s o 1000 registros/s de escritura: para 2 MB/s de entrada hacen falta 2."
  type        = number
  default     = 2

  validation {
    condition     = var.shard_count >= 2 && var.shard_count <= 50
    error_message = "shard_count debe estar entre 2 y 50."
  }
}

variable "retention_hours" {
  description = "Horas que el stream conserva los registros (permite re-procesar). Mínimo 24."
  type        = number
  default     = 24

  validation {
    condition     = var.retention_hours >= 24 && var.retention_hours <= 8760
    error_message = "retention_hours debe estar entre 24 y 8760."
  }
}

variable "s3_prefix" {
  description = "Carpeta del data lake donde Firehose escribe la capa Bronze. Debe terminar en '/'."
  type        = string
  default     = "ingesta/"

  validation {
    condition     = can(regex("^[a-z0-9_-]+/$", var.s3_prefix))
    error_message = "s3_prefix debe ser una carpeta como 'ingesta/' (minúsculas, sin '/' inicial, terminada en '/')."
  }
}

variable "firehose_buffer_size_mb" {
  description = "Tamaño del buffer de Firehose en MB. Firehose escribe en S3 cuando se llena el buffer o pasa el intervalo, lo que ocurra primero."
  type        = number
  default     = 5

  validation {
    condition     = var.firehose_buffer_size_mb >= 1 && var.firehose_buffer_size_mb <= 128
    error_message = "firehose_buffer_size_mb debe estar entre 1 y 128."
  }
}

variable "firehose_buffer_interval_seconds" {
  description = "Intervalo máximo del buffer de Firehose en segundos. 60 da feedback rápido en desarrollo."
  type        = number
  default     = 60

  validation {
    condition     = var.firehose_buffer_interval_seconds >= 60 && var.firehose_buffer_interval_seconds <= 900
    error_message = "firehose_buffer_interval_seconds debe estar entre 60 y 900."
  }
}

variable "log_retention_days" {
  description = "Días de retención de los logs de Firehose en CloudWatch."
  type        = number
  default     = 7

  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 180, 365], var.log_retention_days)
    error_message = "log_retention_days debe ser un valor aceptado por CloudWatch (1, 3, 5, 7, 14, 30, 60, 90, 180 o 365)."
  }
}

variable "tags" {
  description = "Tags adicionales para todos los recursos del módulo."
  type        = map(string)
  default     = {}
}
