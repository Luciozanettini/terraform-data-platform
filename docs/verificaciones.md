# Verificaciones adicionales

Salidas reales de la misma corrida que [PLAN_OUTPUT.md](../PLAN_OUTPUT.md) (2026-11-30), con LocalStack recreado de cero. Todos los comandos de AWS CLI usan `--endpoint-url=http://localhost:4566`.

## Versiones

```text
Terraform v1.17.1
on windows_amd64

Your version of Terraform is out of date! The latest version
is 1.17.2. You can update by downloading from https://developer.hashicorp.com/terraform/install

Terraform v1.17.1
aws-cli/2.41.2 Python/3.14.10 Windows/11 exe/AMD64
TFLint version 0.65.0
```

## Bootstrap del backend (`scripts/bootstrap-backend.sh`)

```text
==> Verificando que LocalStack responda en http://localhost:4566
==> Creando bucket dataplat-tfstate
{
    "Location": "/dataplat-tfstate",
    "BucketArn": "arn:aws:s3:::dataplat-tfstate"
}
==> Activando cifrado SSE (AES256) en dataplat-tfstate
==> Activando versionado (permite recuperar un state anterior)
==> Bloqueando todo acceso público
==> Creando tabla dataplat-tf-locks
==> Listo. Backend: s3://dataplat-tfstate  |  lock: dataplat-tf-locks  |  región: us-east-1
```

## tflocal validate

```text
Success! The configuration is valid.
```

## tflint --recursive

Sin salida y exit code 0: ningún hallazgo con el preset `all`.

```text
(sin salida, exit code 0)
```

## Internet Gateways de la VPC

`aws ec2 describe-internet-gateways --filters Name=attachment.vpc-id,Values=<vpc_id>`: lista vacía, la VPC no tiene salida a internet.

```json
{
    "InternetGateways": []
}
```

## Subredes privadas

Dos subredes en zonas distintas y sin IP pública (`MapPublicIpOnLaunch = False`).

```text
-----------------------------------------
|            DescribeSubnets            |
+-------------+----------------+--------+
|  us-east-1a |  10.10.0.0/24  |  False |
|  us-east-1b |  10.10.1.0/24  |  False |
+-------------+----------------+--------+
```

## Tablas de rutas

Solo la ruta `local` y, en las dos tablas privadas, la ruta al prefix list de S3 por el endpoint (`vpce-...`). Ninguna ruta a `0.0.0.0/0`. La tabla sin subredes es la principal que AWS crea con toda VPC.

```json
[
    {
        "RouteTableId": "rtb-e3e7925b28047ff4a",
        "Subnets": [],
        "Routes": [
            [
                "10.10.0.0/16",
                "local"
            ]
        ]
    },
    {
        "RouteTableId": "rtb-24664985708cdb7dc",
        "Subnets": [
            "subnet-3eeb8ea18b985e49a"
        ],
        "Routes": [
            [
                "10.10.0.0/16",
                "local"
            ],
            [
                "pl-82a73f02101ca15a5",
                "vpce-b0d8d0c6127edc1c5"
            ]
        ]
    },
    {
        "RouteTableId": "rtb-6d724afe2e3df1690",
        "Subnets": [
            "subnet-bcf53235d1b47c2aa"
        ],
        "Routes": [
            [
                "10.10.0.0/16",
                "local"
            ],
            [
                "pl-82a73f02101ca15a5",
                "vpce-b0d8d0c6127edc1c5"
            ]
        ]
    }
]
```

## State remoto: cifrado y locking

State guardado en S3 (`aws s3 ls s3://dataplat-tfstate/environments/dev/`):

```text
2026-11-30 20:41:09      58111 terraform.tfstate
```

Cifrado del bucket del state (`aws s3api get-bucket-encryption --bucket dataplat-tfstate`):

```json
{
    "ServerSideEncryptionConfiguration": {
        "Rules": [
            {
                "ApplyServerSideEncryptionByDefault": {
                    "SSEAlgorithm": "AES256"
                },
                "BucketKeyEnabled": false,
                "BlockedEncryptionTypes": {
                    "EncryptionType": [
                        "SSE-C"
                    ]
                }
            }
        ]
    }
}
```

Tabla de lock (`aws dynamodb describe-table --table-name dataplat-tf-locks`):

```json
[
    "dataplat-tf-locks",
    [
        {
            "AttributeName": "LockID",
            "KeyType": "HASH"
        }
    ],
    "ACTIVE"
]
```

## Segundo plan después del apply

`tflocal plan -detailed-exitcode` devuelve exit 2 por una limitación de LocalStack: guarda la policy del endpoint sin el campo `Version` y Terraform quiere volver a agregarlo. En AWS real el plan da `No changes`. No se usa `ignore_changes` porque ocultaría cambios reales.

```text
Terraform used the selected providers to generate the following execution
plan. Resource actions are indicated with the following symbols:
  ~ update in-place

Terraform will perform the following actions:

  # module.network.aws_vpc_endpoint.s3 will be updated in-place
  ~ resource "aws_vpc_endpoint" "s3" {
        id                         = "vpce-b0d8d0c6127edc1c5"
      ~ policy                     = jsonencode(
          ~ {
              + Version   = "2012-10-17"
                # (1 unchanged attribute hidden)
            }
        )
        tags                       = {
            "Name" = "dataplat-dev-s3-gateway-endpoint"
        }
        # (21 unchanged attributes hidden)

        # (1 unchanged block hidden)
    }

Plan: 0 to add, 1 to change, 0 to destroy.

─────────────────────────────────────────────────────────────────────────────

Note: You didn't use the -out option to save this plan, so Terraform can't
guarantee to take exactly these actions if you run "terraform apply" now.
```
## Políticas IAM desplegadas

Ninguna `Action` ni `Resource` es `"*"`: el único `*` es el sufijo `processed/*`, que limita el permiso a ese prefijo.

Rol de procesamiento, trust policy (`aws iam get-role --role-name dataplat-dev-processing`):

```json
{
    "Statement": [
        {
            "Action": "sts:AssumeRole",
            "Condition": {
                "StringEquals": {
                    "aws:SourceAccount": "000000000000"
                }
            },
            "Effect": "Allow",
            "Principal": {
                "Service": [
                    "lambda.amazonaws.com",
                    "kinesisanalytics.amazonaws.com"
                ]
            },
            "Sid": "AllowDataServicesToAssume"
        }
    ],
    "Version": "2012-10-17"
}
```

Rol de procesamiento, permisos (`aws iam get-role-policy --role-name dataplat-dev-processing --policy-name dataplat-dev-processing-s3-prefix`):

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Action": "s3:ListBucket",
            "Condition": {
                "StringLike": {
                    "s3:prefix": [
                        "processed/",
                        "processed/*"
                    ]
                }
            },
            "Effect": "Allow",
            "Resource": "arn:aws:s3:::dataplat-dev-lake-000000000000",
            "Sid": "ListOnlyProcessingPrefix"
        },
        {
            "Action": [
                "s3:PutObject",
                "s3:GetObject"
            ],
            "Effect": "Allow",
            "Resource": "arn:aws:s3:::dataplat-dev-lake-000000000000/processed/*",
            "Sid": "ReadWriteObjectsInProcessingPrefix"
        }
    ]
}
```

Rol de auditoría, trust policy (`aws iam get-role --role-name dataplat-dev-audit-readonly`):

```json
{
    "Statement": [
        {
            "Action": "sts:AssumeRole",
            "Condition": {
                "Bool": {
                    "aws:MultiFactorAuthPresent": "true"
                }
            },
            "Effect": "Allow",
            "Principal": {
                "AWS": "arn:aws:iam::000000000000:root"
            },
            "Sid": "AllowAuditorsToAssume"
        }
    ],
    "Version": "2012-10-17"
}
```

Rol de auditoría, permisos de solo lectura (`aws iam get-role-policy --role-name dataplat-dev-audit-readonly --policy-name dataplat-dev-audit-readonly`):

```json
{
    "Version": "2012-10-17",
    "Statement": [
        {
            "Action": [
                "s3:GetLifecycleConfiguration",
                "s3:GetEncryptionConfiguration",
                "s3:GetBucketVersioning",
                "s3:GetBucketTagging",
                "s3:GetBucketPublicAccessBlock",
                "s3:GetBucketPolicyStatus",
                "s3:GetBucketPolicy",
                "s3:GetBucketLogging",
                "s3:GetBucketLocation"
            ],
            "Effect": "Allow",
            "Resource": "arn:aws:s3:::dataplat-dev-lake-000000000000",
            "Sid": "ReadDataLakeBucketConfiguration"
        },
        {
            "Action": [
                "iam:ListRoleTags",
                "iam:ListRolePolicies",
                "iam:ListAttachedRolePolicies",
                "iam:GetRolePolicy",
                "iam:GetRole"
            ],
            "Effect": "Allow",
            "Resource": [
                "arn:aws:iam::000000000000:role/dataplat-dev-processing",
                "arn:aws:iam::000000000000:role/dataplat-dev-audit-readonly"
            ],
            "Sid": "ReadPlatformRolesConfiguration"
        }
    ]
}
```

