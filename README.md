# terraform-data-platform

Plataforma de datos en streaming con Terraform modularizado, desplegada **100 % en LocalStack** (nunca AWS real: siempre `tflocal` y `aws --endpoint-url=http://localhost:4566`).

- **Pre-entrega 2** (esta rama, `feature/ingesta-kinesis`): ingesta real-time con Kinesis Data Streams + Firehose. Ver [abajo](#pre-entrega-2-ingesta-real-time).
- **Pre-entrega 1:** infraestructura base (red, IAM, backend remoto). Ver [checklist](#checklist-de-la-consigna).

## Pre-entrega 2: ingesta real-time

```
scripts/producer.py --put_records--> Kinesis Data Stream dataplat-dev-events (PROVISIONED, 2 shards, KMS)
                                              |  alarmas: Read/WriteProvisionedThroughputExceeded
                                              v
                                  Firehose dataplat-dev-ingesta-s3 (buffer 5 MB / 60 s)
                                              v
                    S3 dataplat-dev-lake-<account_id>/ingesta/year=.../month=.../day=.../hour=.../
```

| Requisito | Dónde está | Evidencia |
|---|---|---|
| Carpeta `modules/kinesis` | [modules/kinesis](modules/kinesis/) | — |
| `aws_kinesis_stream` con nombre dinámico (`<proyecto>-<entorno>-events`) | [modules/kinesis/main.tf](modules/kinesis/main.tf) | [describe-stream-summary](docs/ingesta-kinesis.md#stream-provisioned-2-shards-cifrado-kms) |
| Modo **PROVISIONED** con **2 shards** (2 MB/s ÷ 1 MB/s por shard) | [modules/kinesis/main.tf](modules/kinesis/main.tf), [variables](environments/dev/variables.tf) | [diseño de shards](docs/ingesta-kinesis.md#diseño-de-shards) |
| Stream con `encryption_type = "KMS"` (clave KMS propia con rotación) | [modules/kinesis/main.tf](modules/kinesis/main.tf) | [describe-stream-summary](docs/ingesta-kinesis.md#stream-provisioned-2-shards-cifrado-kms) |
| `aws_kinesis_firehose_delivery_stream`: source = el stream, destino S3 del data lake | [modules/kinesis/main.tf](modules/kinesis/main.tf), [environments/dev/main.tf](environments/dev/main.tf) | [describe-delivery-stream](docs/ingesta-kinesis.md#firehose-origen-el-stream-destino-s3-buffer-5-mb--60-s) |
| Buffer de desarrollo: **size = 5 MB, interval = 60 s** | [modules/kinesis/variables.tf](modules/kinesis/variables.tf) | [describe-delivery-stream](docs/ingesta-kinesis.md#firehose-origen-el-stream-destino-s3-buffer-5-mb--60-s) |
| Prefijo dinámico `ingesta/year=!{timestamp:yyyy}/...` | [modules/kinesis/main.tf](modules/kinesis/main.tf) | [s3 ls](#3-archivos-generados-por-firehose) |
| `aws_iam_role` de Firehose: leer el stream, escribir en el bucket, logs en CloudWatch (sin `"*"`) | [modules/kinesis/main.tf](modules/kinesis/main.tf) | [policy desplegada](docs/ingesta-kinesis.md#rol-de-firehose-mínimo-privilegio) |
| Alarmas de CloudWatch `ReadProvisionedThroughputExceeded` y `WriteProvisionedThroughputExceeded` | [modules/kinesis/main.tf](modules/kinesis/main.tf) | [describe-alarms](docs/ingesta-kinesis.md#alarmas-de-throttling) |
| Productor Python (Boto3) con `endpoint_url` local, 100 registros con `put_records`, PartitionKey variable | [scripts/producer.py](scripts/producer.py) | [tabla por ShardId](#2-distribución-por-shardid-productor-python) |
| Validación: `tflocal validate`, `tflint`, `plan` (28 to add) y `apply` | — | [plan y apply](docs/ingesta-kinesis.md#recursos-nuevos-del-plan) |

### Cómo probarlo

Con LocalStack arriba y el backend creado (pasos 1 a 3 de la [puesta en marcha](#puesta-en-marcha)):

```bash
cd environments/dev && tflocal init && tflocal apply && cd ../..
pip install boto3
python scripts/producer.py --stream dataplat-dev-events --records 100
aws --endpoint-url=http://localhost:4566 s3 ls s3://dataplat-dev-lake-000000000000/ingesta/ --recursive
```

### 1. Evento de prueba con AWS CLI

```bash
aws --endpoint-url=http://localhost:4566 kinesis put-record --stream-name dataplat-dev-events \
  --partition-key user-test-001 --cli-binary-format raw-in-base64-out \
  --data '{"event_id":"test-001","user_id":"user-test-001","event_type":"page_view"}'
```

```json
{
    "ShardId": "shardId-000000000000",
    "SequenceNumber": "49680738035735724741294798958633047247955018237062676482",
    "EncryptionType": "KMS"
}
```

### 2. Distribución por ShardId (productor Python)

`python scripts/producer.py --stream dataplat-dev-events --records 100`. La PartitionKey es un `user_id` aleatorio (uuid4): alta cardinalidad, sin hot shards. Una clave constante mandaría los 100 registros a un solo shard.

| ShardId | Registros | % |
|---|---|---|
| shardId-000000000000 | 52 | 52 % |
| shardId-000000000001 | 48 | 48 % |
| **Total** | **100** | 100 % |

### 3. Archivos generados por Firehose

`aws --endpoint-url=http://localhost:4566 s3 ls s3://dataplat-dev-lake-000000000000/ingesta/ --recursive`: el primer archivo tiene el evento de prueba y los otros dos los 100 registros del productor (52 + 48 líneas JSON).

```text
2026-12-01 10:07:02         74 ingesta/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/hour=!{timestamp:HH}/2026/12/01/13/dataplat-dev-ingesta-s3-2026-12-01-13-07-02-ca2cb9df-1947-4081-9484-1f90855ace69
2026-12-01 10:07:03       9244 ingesta/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/hour=!{timestamp:HH}/2026/12/01/13/dataplat-dev-ingesta-s3-2026-12-01-13-07-03-faf76d16-cdcf-454b-aa38-38c722f01ecb
2026-12-01 10:07:04       8542 ingesta/year=!{timestamp:yyyy}/month=!{timestamp:MM}/day=!{timestamp:dd}/hour=!{timestamp:HH}/2026/12/01/13/dataplat-dev-ingesta-s3-2026-12-01-13-07-04-6b6f521e-cd64-419b-895f-dc7647601fff
```

> **LocalStack** no reemplaza las expresiones `!{timestamp:...}` (las deja literales y agrega su fecha) y entrega sin esperar el buffer. En AWS real el archivo queda en `ingesta/year=2026/month=12/day=01/hour=13/`. Detalle y demás evidencias: [docs/ingesta-kinesis.md](docs/ingesta-kinesis.md).

## Checklist de la consigna

| Requisito | Dónde está | Evidencia |
|---|---|---|
| `modules/` con `network` e `identity` | [modules/network](modules/network/), [modules/identity](modules/identity/) | — |
| `environments/dev/` llama a los módulos y configura el backend | [environments/dev/main.tf](environments/dev/main.tf), [environments/dev/backend.tf](environments/dev/backend.tf) | — |
| `docker-compose.yml` en la raíz (contenido provisto, sin cambios) | [docker-compose.yml](docker-compose.yml) | — |
| `variables.tf` con tipo y descripción: entorno, región, CIDR de la VPC | [environments/dev/variables.tf](environments/dev/variables.tf) | `tflint` sin hallazgos (reglas de variables tipadas y documentadas) |
| VPC con 2 subredes privadas en AZs distintas | [modules/network/main.tf](modules/network/main.tf) | [verificaciones: subredes](docs/verificaciones.md#subredes-privadas) |
| Sin acceso desde internet (sin IGW, sin NAT, sin IP pública) | [modules/network/main.tf](modules/network/main.tf) | [verificaciones: IGW y rutas](docs/verificaciones.md#internet-gateways-de-la-vpc) |
| S3 Gateway Endpoint asociado a las tablas de rutas privadas | [modules/network/main.tf](modules/network/main.tf) | [PLAN_OUTPUT §3](PLAN_OUTPUT.md#3-aws-ec2-describe-vpc-endpoints) |
| Rol de procesamiento (Lambda/Flink): solo `s3:ListBucket`, `s3:GetObject`, `s3:PutObject` sobre el prefijo `processed/` | [modules/identity/main.tf](modules/identity/main.tf) | [verificaciones: IAM](docs/verificaciones.md#políticas-iam-desplegadas) |
| Rol de plano de control de solo lectura (auditoría) | [modules/identity/main.tf](modules/identity/main.tf) | [verificaciones: IAM](docs/verificaciones.md#políticas-iam-desplegadas) |
| Ningún permiso con `"*"` | [modules/identity/main.tf](modules/identity/main.tf) | [verificaciones: IAM](docs/verificaciones.md#políticas-iam-desplegadas) y [Seguridad](#seguridad) |
| Backend S3 con cifrado SSE + tabla DynamoDB para locking, creados con AWS CLI | [scripts/bootstrap-backend.sh](scripts/bootstrap-backend.sh), [environments/dev/backend.tf](environments/dev/backend.tf) | [verificaciones: state](docs/verificaciones.md#state-remoto-cifrado-y-locking) |
| Outputs `vpc_id`, `private_subnet_ids`, ARNs de los roles | [environments/dev/outputs.tf](environments/dev/outputs.tf) | [PLAN_OUTPUT §2](PLAN_OUTPUT.md#2-tflocal-apply) (final) |
| `tflocal validate`, `tflint`, `tflocal plan`, `tflocal apply` | — | [verificaciones](docs/verificaciones.md), [PLAN_OUTPUT](PLAN_OUTPUT.md) |
| `PLAN_OUTPUT.md` con plan, apply y `describe-vpc-endpoints` | [PLAN_OUTPUT.md](PLAN_OUTPUT.md) | — |
| Repo limpio: sin `.terraform/`, `*.tfstate*`, `checkpoints/` ni secretos | [.gitignore](.gitignore) | `git ls-files` no los lista |
| Módulo de red reutilizable para prod | [modules/network](modules/network/) | Ver [Reutilizar para prod](#reutilizar-para-prod) |

## Qué se crea en la Pre-entrega 1 (18 recursos)

```
VPC 10.10.0.0/16  (sin Internet Gateway, sin NAT, sin rutas a 0.0.0.0/0)
├── subred privada us-east-1a 10.10.0.0/24 ── tabla de rutas privada ─┐
├── subred privada us-east-1b 10.10.1.0/24 ── tabla de rutas privada ─┤
└── S3 Gateway Endpoint (policy restrictiva) ◄────────────────────────┘
S3   dataplat-dev-lake-<account_id>   cifrado, versionado, sin acceso público (raw/ y processed/)
IAM  dataplat-dev-processing          ListBucket/GetObject/PutObject solo en processed/
     dataplat-dev-audit-readonly      lee configuración (no datos), se asume con MFA
Backend (bootstrap con AWS CLI): s3://dataplat-tfstate (SSE AES256, versionado) + DynamoDB dataplat-tf-locks
```

## Requisitos

Docker Desktop (8 GB de RAM), Terraform >= 1.5, `tflocal` (`pip install terraform-local`), AWS CLI v2, Python >= 3.10 y un token de LocalStack. Opcional: TFLint. Versiones probadas en [docs/verificaciones.md](docs/verificaciones.md#versiones).

## Puesta en marcha

En Windows, correr los comandos en **Git Bash** (el bootstrap es un script de bash). Todo se ejecuta desde la raíz del repo salvo que se indique.

**1. Token de LocalStack y credenciales de prueba.** El token va solo en la variable de entorno, nunca en un archivo:

```bash
export LOCALSTACK_AUTH_TOKEN="<tu-token>"
export AWS_ACCESS_KEY_ID=test AWS_SECRET_ACCESS_KEY=test AWS_DEFAULT_REGION=us-east-1
```

**2. Levantar el entorno** y esperar a que LocalStack responda:

```bash
docker compose up -d
curl http://localhost:4566/_localstack/health    # s3, dynamodb, ec2, iam: "available"
```

**3. Bootstrap del backend** (bucket del state con SSE + versionado y tabla de lock), con AWS CLI contra LocalStack. Es idempotente:

```bash
./scripts/bootstrap-backend.sh
```

**4. Inicializar, validar y desplegar:**

```bash
cd environments/dev
tflocal init        # usa el backend S3 + DynamoDB de LocalStack
tflocal validate
tflint --recursive --chdir ../..   # opcional
tflocal plan        # 28 to add (18 de la Pre-entrega 1 + 10 de Kinesis)
tflocal apply       # confirmar con "yes"; muestra los outputs
```

**5. Verificar** (desde `environments/dev`):

```bash
EP=http://localhost:4566
aws --endpoint-url=$EP ec2 describe-vpc-endpoints                                  # Gateway, available, 2 route tables
aws --endpoint-url=$EP ec2 describe-internet-gateways --filters Name=attachment.vpc-id,Values=$(tflocal output -raw vpc_id)   # []
aws --endpoint-url=$EP s3api get-bucket-encryption --bucket dataplat-tfstate        # AES256
aws --endpoint-url=$EP s3 ls s3://dataplat-tfstate/environments/dev/                # terraform.tfstate
tflocal output                                                                     # vpc_id, private_subnet_ids, ARNs
```

**6. Apagar:** `tflocal destroy` y después `docker compose down` (LocalStack no guarda datos entre reinicios: hay que repetir desde el paso 2).

## Estructura

```
├── docker-compose.yml            LocalStack + Postgres + Flink (provisto por la consigna)
├── scripts/bootstrap-backend.sh  Crea bucket del state y tabla de lock (AWS CLI)
├── scripts/producer.py           Productor simulado: 100 eventos a Kinesis con put_records
├── modules/
│   ├── network/                  VPC, subredes privadas, rutas, S3 Gateway Endpoint
│   ├── identity/                 Rol de procesamiento y rol de auditoría
│   └── kinesis/                  Stream (KMS), Firehose a S3, rol de Firehose y alarmas
├── environments/dev/             Root module: backend.tf, provider.tf, main.tf,
│                                 variables.tf, outputs.tf, terraform.tfvars
├── PLAN_OUTPUT.md                Salida real de plan, apply y describe-vpc-endpoints
└── docs/                         ingesta-kinesis.md y verificaciones.md (evidencias), diseno.md
```

Cada módulo tiene `versions.tf`, `variables.tf` (todas con `type`, `description` y validaciones), `main.tf` y `outputs.tf`. Los recursos se conectan solo por outputs y data sources: no hay IDs ni ARNs escritos a mano.

## Seguridad

- **Red cerrada:** sin Internet Gateway ni NAT, `map_public_ip_on_launch = false`, security group por defecto sin reglas. S3 se alcanza solo por el Gateway Endpoint, cuya policy limita el acceso al rol de procesamiento, a 3 acciones y al bucket del data lake.
- **IAM sin comodines:** ninguna `Action` ni `Resource` es `"*"`. El único `*` es el sufijo del prefijo (`<bucket>/processed/*`), que **acota** el permiso a esa carpeta. El rol de procesamiento solo lo asumen Lambda y Managed Flink de esta cuenta (`aws:SourceAccount`); el de auditoría no tiene `s3:GetObject` y exige MFA.
- **State:** remoto en S3 cifrado (SSE AES256) y versionado, con lock en DynamoDB. Nada sensible en git y el token de LocalStack solo como variable de entorno.

## Reutilizar para prod

Copiar `environments/dev` a `environments/prod`, cambiar la `key` del backend a `environments/prod/terraform.tfstate` y en `terraform.tfvars` usar `environment = "prod"` y un `vpc_cidr` que no se solape (ej. `10.20.0.0/16`). Los módulos no cambian. En prod, `force_destroy` del bucket queda desactivado solo.

Detalle de módulos (variables y outputs), decisiones de diseño, convenciones y problemas frecuentes: [docs/diseno.md](docs/diseno.md).
