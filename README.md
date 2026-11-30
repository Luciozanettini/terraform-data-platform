# terraform-data-platform

Pre-entrega 1: infraestructura base con entorno de desarrollo e IAM core. Terraform modularizado, desplegado **100 % en LocalStack** (nunca AWS real: siempre `tflocal` y `aws --endpoint-url=http://localhost:4566`).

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

## Qué se crea (18 recursos)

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
tflocal plan        # 18 to add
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
├── modules/
│   ├── network/                  VPC, subredes privadas, rutas, S3 Gateway Endpoint
│   └── identity/                 Rol de procesamiento y rol de auditoría
├── environments/dev/             Root module: backend.tf, provider.tf, main.tf,
│                                 variables.tf, outputs.tf, terraform.tfvars
├── PLAN_OUTPUT.md                Salida real de plan, apply y describe-vpc-endpoints
└── docs/                         verificaciones.md (evidencias) y diseno.md (decisiones)
```

Cada módulo tiene `versions.tf`, `variables.tf` (todas con `type`, `description` y validaciones), `main.tf` y `outputs.tf`. Los recursos se conectan solo por outputs y data sources: no hay IDs ni ARNs escritos a mano.

## Seguridad

- **Red cerrada:** sin Internet Gateway ni NAT, `map_public_ip_on_launch = false`, security group por defecto sin reglas. S3 se alcanza solo por el Gateway Endpoint, cuya policy limita el acceso al rol de procesamiento, a 3 acciones y al bucket del data lake.
- **IAM sin comodines:** ninguna `Action` ni `Resource` es `"*"`. El único `*` es el sufijo del prefijo (`<bucket>/processed/*`), que **acota** el permiso a esa carpeta. El rol de procesamiento solo lo asumen Lambda y Managed Flink de esta cuenta (`aws:SourceAccount`); el de auditoría no tiene `s3:GetObject` y exige MFA.
- **State:** remoto en S3 cifrado (SSE AES256) y versionado, con lock en DynamoDB. Nada sensible en git y el token de LocalStack solo como variable de entorno.

## Reutilizar para prod

Copiar `environments/dev` a `environments/prod`, cambiar la `key` del backend a `environments/prod/terraform.tfstate` y en `terraform.tfvars` usar `environment = "prod"` y un `vpc_cidr` que no se solape (ej. `10.20.0.0/16`). Los módulos no cambian. En prod, `force_destroy` del bucket queda desactivado solo.

Detalle de módulos (variables y outputs), decisiones de diseño, convenciones y problemas frecuentes: [docs/diseno.md](docs/diseno.md).
