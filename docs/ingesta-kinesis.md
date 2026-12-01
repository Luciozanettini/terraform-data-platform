# Pre-entrega 2: evidencias de la ingesta con Kinesis

Salidas reales contra LocalStack (2026-12-01), copiadas sin editar. Resumen y pasos en el [README](../README.md#pre-entrega-2-ingesta-real-time).

## Diseño de shards

Throughput esperado de entrada: **2 MB/s**. Cada shard acepta **1 MB/s o 1000 registros/s** de escritura, así que hacen falta **2 shards** (`kinesis_shard_count = 2`, modo PROVISIONED). Con más tráfico se sube la variable o se hace *resharding*.

## Recursos nuevos del plan

`tflocal plan` en `environments/dev`: **28 to add** (18 de la Pre-entrega 1 + 10 del módulo `kinesis`). Recursos del módulo:

```text
  # module.kinesis.aws_cloudwatch_log_group.firehose will be created
  # module.kinesis.aws_cloudwatch_log_stream.firehose_s3 will be created
  # module.kinesis.aws_cloudwatch_metric_alarm.throughput_exceeded["read"] will be created
  # module.kinesis.aws_cloudwatch_metric_alarm.throughput_exceeded["write"] will be created
  # module.kinesis.aws_iam_role.firehose will be created
  # module.kinesis.aws_iam_role_policy.firehose will be created
  # module.kinesis.aws_kinesis_firehose_delivery_stream.this will be created
  # module.kinesis.aws_kinesis_stream.this will be created
  # module.kinesis.aws_kms_alias.stream will be created
  # module.kinesis.aws_kms_key.stream will be created
```

`tflocal apply`:

```text
Apply complete! Resources: 28 added, 0 changed, 0 destroyed.

Outputs:

audit_role_arn = "arn:aws:iam::000000000000:role/dataplat-dev-audit-readonly"
data_lake_bucket_arn = "arn:aws:s3:::dataplat-dev-lake-000000000000"
data_lake_bucket_name = "dataplat-dev-lake-000000000000"
firehose_name = "dataplat-dev-ingesta-s3"
kinesis_alarm_names = [
  "dataplat-dev-events-read-throughput-exceeded",
  "dataplat-dev-events-write-throughput-exceeded",
]
kinesis_stream_arn = "arn:aws:kinesis:us-east-1:000000000000:stream/dataplat-dev-events"
kinesis_stream_name = "dataplat-dev-events"
private_subnet_ids = [
  "subnet-0f3224f12229a52d3",
  "subnet-f568a3692f1195244",
]
processing_role_arn = "arn:aws:iam::000000000000:role/dataplat-dev-processing"
s3_vpc_endpoint_id = "vpce-7254707be166d8cc5"
vpc_id = "vpc-4ea520707bfb525db"
```

## Stream: PROVISIONED, 2 shards, cifrado KMS

`aws kinesis describe-stream-summary --stream-name dataplat-dev-events` (nombre, estado, modo, shards, cifrado, clave):

```json
[
    "dataplat-dev-events",
    "ACTIVE",
    "PROVISIONED",
    2,
    "KMS",
    "arn:aws:kms:us-east-1:000000000000:key/3829492c-16b6-4533-a311-d9b39a038aa6"
]
```

## Firehose: origen el stream, destino S3, buffer 5 MB / 60 s

`aws firehose describe-delivery-stream --delivery-stream-name dataplat-dev-ingesta-s3` (estado, stream de origen, buffering):

```json
[
    "ACTIVE",
    "arn:aws:kinesis:us-east-1:000000000000:stream/dataplat-dev-events",
    {
        "SizeInMBs": 5,
        "IntervalInSeconds": 60
    }
]
```

## Rol de Firehose (mínimo privilegio)

`aws iam get-role-policy --role-name dataplat-dev-ingesta-s3-role --policy-name dataplat-dev-ingesta-s3-policy`: lee solo este stream, descifra solo vía Kinesis, escribe solo en `ingesta/` e `ingesta-errores/` y publica logs solo en su log stream. Ningún `Action` ni `Resource` es `"*"`; el `*` final de `ingesta/*` es el sufijo del prefijo.

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Action": [
                "kinesis:ListShards",
                "kinesis:GetShardIterator",
                "kinesis:GetRecords",
                "kinesis:DescribeStreamSummary",
                "kinesis:DescribeStream"
            ],
            "Effect": "Allow",
            "Resource": "arn:aws:kinesis:us-east-1:000000000000:stream/dataplat-dev-events",
            "Sid": "ReadSourceStream"
        },
        {
            "Action": "kms:Decrypt",
            "Condition": {
                "StringEquals": {
                    "kms:ViaService": "kinesis.us-east-1.amazonaws.com"
                }
            },
            "Effect": "Allow",
            "Resource": "arn:aws:kms:us-east-1:000000000000:key/3829492c-16b6-4533-a311-d9b39a038aa6",
            "Sid": "DecryptStreamRecords"
        },
        {
            "Action": [
                "s3:ListBucketMultipartUploads",
                "s3:ListBucket",
                "s3:GetBucketLocation"
            ],
            "Effect": "Allow",
            "Resource": "arn:aws:s3:::dataplat-dev-lake-000000000000",
            "Sid": "DataLakeBucketLevel"
        },
        {
            "Action": [
                "s3:PutObject",
                "s3:AbortMultipartUpload"
            ],
            "Effect": "Allow",
            "Resource": [
                "arn:aws:s3:::dataplat-dev-lake-000000000000/ingesta/*",
                "arn:aws:s3:::dataplat-dev-lake-000000000000/ingesta-errores/*"
            ],
            "Sid": "WriteIngestPrefixesOnly"
        },
        {
            "Action": "logs:PutLogEvents",
            "Effect": "Allow",
            "Resource": "arn:aws:logs:us-east-1:000000000000:log-group:/aws/kinesisfirehose/dataplat-dev-ingesta-s3:log-stream:S3Delivery",
            "Sid": "WriteDeliveryLogs"
        }
    ]
}
```

## Alarmas de throttling

`aws cloudwatch describe-alarms --alarm-name-prefix dataplat-dev-events`: suma > 0 en 1 minuto dispara la alarma.

```text
---------------------------------------------------------------------------------------------------------------------
|                                                  DescribeAlarms                                                   |
+------------------------------------------------+--------------------------------------+--------------+------+-----+
|  dataplat-dev-events-write-throughput-exceeded |  WriteProvisionedThroughputExceeded  |  AWS/Kinesis |  0.0 |  OK |
|  dataplat-dev-events-read-throughput-exceeded  |  ReadProvisionedThroughputExceeded   |  AWS/Kinesis |  0.0 |  OK |
+------------------------------------------------+--------------------------------------+--------------+------+-----+
```

## Limitaciones de LocalStack

- **Prefijo dinámico:** LocalStack no reemplaza las expresiones `!{timestamp:yyyy}` del prefijo: las deja literales y agrega su propia fecha (`2026/12/01/13/`). En AWS real el archivo queda en `ingesta/year=2026/month=12/day=01/hour=13/`.
- **Buffering:** LocalStack entrega casi enseguida, sin esperar los 60 s ni los 5 MB; por eso aparecen varios archivos chicos.
- **Métricas:** LocalStack no genera las métricas de throttling de Kinesis; las alarmas se crean y quedan en `OK`. La distribución por shard se mide desde el productor.
- **Segundo plan:** muestra 1 cambio en la policy del endpoint de S3 de la Pre-entrega 1 (LocalStack descarta el campo `Version`, ver [verificaciones.md](verificaciones.md#segundo-plan-después-del-apply)). El módulo `kinesis` no muestra cambios.
