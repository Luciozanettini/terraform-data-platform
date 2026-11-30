# Diseño y decisiones técnicas

Detalle de diseño del proyecto. Para levantarlo y verificar la consigna, ver el [README](../README.md).

## ¿Por qué separar en varios archivos y no un único `main.tf`?

Terraform lee todos los `.tf` de una carpeta como si fueran un solo archivo, así que separarlos no cambia el resultado: es para las personas que leen y revisan el código. Cada archivo responde una pregunta:

| Archivo | Pregunta que responde | Quién lo toca |
|---|---|---|
| `versions.tf` / `provider.tf` | ¿Qué versiones de Terraform y del provider? ¿Contra qué región y con qué tags? | Casi nunca; un cambio acá afecta todo |
| `backend.tf` | ¿Dónde se guarda el state y cómo se bloquea? | Una vez por entorno |
| `variables.tf` | ¿Qué se puede configurar desde afuera? Es el "contrato" del módulo o entorno | Quien agrega una opción nueva |
| `main.tf` | ¿Qué recursos se crean y cómo se conectan? | El día a día |
| `outputs.tf` | ¿Qué datos se exponen para que otros los consuman? | Quien necesita conectar piezas |
| `terraform.tfvars` | ¿Con qué valores concretos se despliega este entorno? | Cambia entre dev y prod; el código no |

Las ventajas concretas:
- **Code reviews más claras:** un PR que solo toca `terraform.tfvars` cambia valores, no lógica.
- **Menos conflictos en git** cuando varias personas trabajan a la vez.
- **Módulos fáciles de usar:** para saber cómo usar `modules/network` alcanza con leer su `variables.tf` y su `outputs.tf`, sin entrar al `main.tf`.

Con el mismo criterio, el código está separado en **módulos por dominio** (red e identidad) y en **entornos que los componen** (`environments/dev`), en vez de un módulo gigante que haga todo.

---

## Módulos

### `modules/network`

| Variable | Tipo | Default | Descripción |
|---|---|---|---|
| `name_prefix` | `string` | — | Prefijo de nombres (`dataplat-dev`) |
| `vpc_cidr` | `string` | — | CIDR de la VPC |
| `availability_zones` | `list(string)` | — | Una subred privada por zona; mínimo 2, sin repetir |
| `subnet_newbits` | `number` | `8` | Bits extra para cada subred (`/16` + 8 = `/24`) |
| `s3_endpoint_bucket_arns` | `list(string)` | — | Buckets a los que se puede llegar por el endpoint de S3 (mínimo 1) |
| `s3_endpoint_allowed_principal_arns` | `list(string)` | — | Roles o usuarios IAM que pueden usar el endpoint (mínimo 1) |
| `s3_endpoint_allowed_actions` | `list(string)` | `ListBucket`, `GetObject`, `PutObject` | Acciones de S3 permitidas por el endpoint, sin comodines |
| `tags` | `map(string)` | `{}` | Tags adicionales |

Outputs: `vpc_id`, `vpc_cidr_block`, `private_subnet_ids`, `private_route_table_ids`, `s3_vpc_endpoint_id`.

### `modules/identity`

| Variable | Tipo | Default | Descripción |
|---|---|---|---|
| `name_prefix` | `string` | — | Prefijo de nombres |
| `data_bucket_arn` | `string` | — | ARN del bucket del data lake (llega como output, nunca escrito a mano) |
| `processing_prefix` | `string` | — | Carpeta del bucket habilitada para el rol de procesamiento (`processed/`) |
| `processing_trusted_services` | `list(string)` | Lambda y Managed Flink | Servicios que pueden asumir el rol de procesamiento |
| `audit_trusted_principal_arns` | `list(string)` | `[]` (la cuenta actual) | Quién puede asumir el rol de auditoría |
| `audit_require_mfa` | `bool` | `true` | Exige MFA para asumir el rol de auditoría |
| `tags` | `map(string)` | `{}` | Tags adicionales |

Outputs: `processing_role_arn`, `processing_role_name`, `audit_role_arn`, `audit_role_name`.

---

## Decisiones de diseño y seguridad

### Red cerrada

- **Sin Internet Gateway, sin NAT, sin rutas a `0.0.0.0/0`.** Nada dentro de la VPC puede salir a internet ni ser alcanzado desde afuera.
- **`map_public_ip_on_launch = false`** en todas las subredes.
- **S3 por Gateway Endpoint:** agrega a cada tabla de rutas privada una ruta al *prefix list* de S3, así el tráfico a S3 viaja por la red interna de AWS. No tiene costo.
- **Policy restrictiva en el endpoint:** sin policy, AWS deja el endpoint con acceso total a cualquier bucket de cualquier cuenta, lo que permitiría sacar datos de la VPC a un bucket ajeno. La policy limita el endpoint a:
  - **Principal:** solo el rol de procesamiento (llega por output del módulo identity), no `"*"`.
  - **Action:** solo `s3:ListBucket`, `s3:GetObject` y `s3:PutObject`, listadas una por una.
  - **Resource:** solo el bucket del data lake y sus objetos. El ARN llega por output, nunca escrito a mano.
  - El único `*` es el sufijo `<bucket>/*` del recurso: es la forma que tiene AWS de nombrar "los objetos de este bucket" y no se puede evitar sin listar cada objeto. No abre el acceso a otros buckets.
  - Es un segundo filtro: un pedido a S3 desde la VPC tiene que cumplir la policy del endpoint **y** la política IAM del rol.
  - En LocalStack, después del `apply` el `plan` sigue mostrando un cambio en esta policy: LocalStack guarda la policy sin el campo `Version` y Terraform quiere volver a agregarlo. En AWS real no pasa. Detalle en [verificaciones.md](verificaciones.md#segundo-plan-después-del-apply).
- **Security group por defecto sin reglas:** por defecto AWS permite todo el tráfico entre recursos que lo usan; vaciarlo hace que cualquier recurso creado sin security group propio quede aislado.
- **Subredes con `for_each` por zona:** agregar una zona no destruye ni recrea las existentes.

### IAM sin comodines

- **Ninguna acción ni recurso `"*"`.** No hay `Action: "*"`, `s3:*` ni `Resource: "*"`; las acciones se listan una por una y los recursos se limitan por ARN.
- **Rol de procesamiento:** `s3:ListBucket` sobre el bucket con la condición `s3:prefix` = `processed/`, y `s3:GetObject` / `s3:PutObject` sobre `arn:aws:s3:::<bucket>/processed/*`. Ese `*` final es el sufijo del prefijo: es lo que **restringe** el permiso a esa carpeta, no un comodín amplio. No tiene `DeleteObject` ni acceso a `raw/`.
- **Trust del rol de procesamiento** limitado a `lambda.amazonaws.com` y `kinesisanalytics.amazonaws.com` (Managed Service for Apache Flink), y solo cuando actúan para esta cuenta (`aws:SourceAccount`, protección contra *confused deputy*).
- **Rol de auditoría (plano de control):** lee la configuración del bucket del data lake (cifrado, versionado, bloqueo público, políticas, lifecycle, tags) y de los dos roles (`iam:GetRole`, `GetRolePolicy`, etc.). **No** tiene `s3:GetObject`: audita cómo está configurado, no lee datos. Se asume solo con MFA.
- **Por qué el rol de auditoría no incluye `ec2:Describe*`:** esas acciones no admiten permisos a nivel de recurso y AWS exige `Resource: "*"`. Para cumplir la regla de cero comodines se dejaron afuera; si se quisiera auditar la red, habría que aceptar esa excepción documentada.

### State y secretos

- **State remoto** en S3 cifrado (SSE AES256) y versionado, con lock en DynamoDB para que dos `apply` simultáneos no lo corrompan.
  - Terraform 1.11+ marca `dynamodb_table` como deprecado y recomienda `use_lockfile` (lock nativo en S3). Se mantiene DynamoDB porque lo pide la consigna; migrar es cambiar una línea en `backend.tf`.
- **Nada sensible en git:** `.gitignore` excluye `.terraform/`, `*.tfstate*`, `checkpoints/`, `.env` y `*.secret.tfvars`.
- **Token de LocalStack** solo como variable de entorno.
- **Sin IDs ni ARNs hardcodeados:** el bucket se pasa al módulo de identidad por output; el account ID, la partición, la región y las zonas salen de *data sources*.

### Protección contra borrados y blast radius

- **`prevent_destroy` no se usa en dev, a propósito.** `lifecycle { prevent_destroy = true }` hace que Terraform se niegue a borrar un recurso: es la protección recomendada para el storage crítico de producción. Hay dos motivos para no usarlo acá:
  - En dev, LocalStack se recrea seguido y `tflocal destroy` tiene que poder limpiar todo.
  - `prevent_destroy` no acepta variables: no se puede escribir `prevent_destroy = var.environment == "prod"`. Si estuviera en el código compartido, también bloquearía dev.
- **Cómo se protege prod:**
  - `force_destroy = var.environment != "prod"`: en prod, Terraform no puede borrar el bucket del data lake si tiene objetos.
  - El versionado del bucket permite recuperar objetos sobrescritos o borrados.
  - En el root module de prod (`environments/prod/main.tf`) se agregaría `prevent_destroy = true` al bucket del data lake. Ese archivo es solo de prod y no afecta a dev.
- **Un state por entorno:** cada entorno tiene su propia `key` en el backend (`environments/dev/terraform.tfstate`, `environments/prod/terraform.tfstate`).
  - Un `apply` o `destroy` en `environments/dev` no puede tocar prod.
  - Por eso los entornos son carpetas separadas y no un `for_each` sobre `["dev", "prod"]`: con un `for_each`, dev y prod compartirían el mismo state.
- **Próximo paso, states por dominio:** hoy cada entorno tiene un solo state con red, IAM y data lake, que son 18 recursos y se planifican rápido. Cuando se sumen Kinesis, Flink y Redshift conviene separarlos en proyectos independientes (red, identidad, ingesta, procesamiento), cada uno con su `key`.
  - Los states chicos son más rápidos de planificar.
  - Reducen el **blast radius**: un error o un lock trabado en el state de Flink no impide cambiar la red.
  - Los módulos ya están separados por dominio, así que la división es mover las llamadas a carpetas distintas y conectarlas con `terraform_remote_state` o con *data sources*.

---

## Reutilizar para prod

Los módulos no tienen nada atado a dev. Para un entorno nuevo:

1. Copiar `environments/dev` a `environments/prod`.
2. En `backend.tf`, cambiar `key` a `environments/prod/terraform.tfstate`.
3. En `terraform.tfvars`, cambiar `environment = "prod"`, un `vpc_cidr` que no se solape (ej. `10.20.0.0/16`) y, si se quiere más disponibilidad, `az_count = 3`.

En prod, `force_destroy` del bucket queda desactivado automáticamente (`environment != "prod"`).

---

## Convenciones

**Nombres:** `<proyecto>-<entorno>-<componente>[-<sufijo>]`, por ejemplo `dataplat-dev-processing` o `dataplat-dev-lake-000000000000`. Solo minúsculas, números y guiones (válido para S3, IAM y Flink). El prefijo se calcula una sola vez en `local.name_prefix`.

**Tags:** el bloque `default_tags` del provider agrega a todos los recursos, incluidos los de los módulos:

| Tag | Origen |
|---|---|
| `Project` | `var.project_name` |
| `Environment` | `var.environment` |
| `Owner` | `var.owner` |
| `CostCenter` | `var.cost_center` |
| `ManagedBy` | `terraform` |

---

## Problemas frecuentes

| Síntoma | Causa y solución |
|---|---|
| `LocalStack no responde` al correr el bootstrap | El contenedor no está arriba o todavía arranca. `docker compose ps` y esperar al health check. |
| LocalStack arranca pero falla con error de licencia | Falta `LOCALSTACK_AUTH_TOKEN` en la terminal desde la que se corrió `docker compose`. Configurarlo (paso 1) y abrir una terminal nueva. |
| `tflocal init` falla con `NoSuchBucket` | No se corrió el bootstrap, o LocalStack se reinició y perdió los datos. Repetir el paso 4. |
| `Error acquiring the state lock` | Quedó un lock de un `apply` cortado. `tflocal force-unlock <LOCK_ID>` con el ID que muestra el error. |
| `bash: ./scripts/bootstrap-backend.sh: /bin/bash^M` | El script tiene fin de línea CRLF. El repo lo fuerza a LF con `.gitattributes`; volver a clonar o `git checkout -- scripts/`. |
| `tflocal: command not found` | El directorio de scripts de Python no está en el `PATH`. Reinstalar con `pip install terraform-local` y abrir una terminal nueva. |
