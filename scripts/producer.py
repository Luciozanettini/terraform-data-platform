"""Productor simulado: envía eventos al Kinesis Data Stream de LocalStack.

Manda N registros con put_records (en lotes), usando como PartitionKey un
user_id aleatorio (uuid4). Una clave de alta cardinalidad reparte la carga
entre los shards y evita los "hot shards" que genera una clave constante.

Al final imprime, en una tabla Markdown, cuántos registros cayeron en cada
ShardId según las respuestas de Kinesis.

Uso (con LocalStack corriendo y el entorno dev aplicado):
    python scripts/producer.py --stream dataplat-dev-events --records 100
"""

import argparse
import json
import random
import uuid
from collections import Counter
from datetime import datetime, timezone

import boto3

# Único lugar donde se define a dónde apuntan los clientes: nunca AWS real.
LOCALSTACK_ENDPOINT = "http://localhost:4566"
REGION = "us-east-1"

# put_records acepta hasta 500 registros por llamada.
MAX_BATCH = 500

EVENT_TYPES = ["page_view", "add_to_cart", "checkout", "search", "login"]


def kinesis_client():
    """Cliente de Kinesis apuntando a LocalStack con credenciales de prueba."""
    return boto3.client(
        "kinesis",
        endpoint_url=LOCALSTACK_ENDPOINT,
        region_name=REGION,
        aws_access_key_id="test",
        aws_secret_access_key="test",
    )


def build_event():
    """Arma un evento de clickstream con un user_id único."""
    return {
        "event_id": str(uuid.uuid4()),
        "user_id": str(uuid.uuid4()),
        "event_type": random.choice(EVENT_TYPES),
        "event_ts": datetime.now(timezone.utc).isoformat(),
    }


def send_records(client, stream_name, total):
    """Envía `total` eventos y devuelve un Counter {ShardId: cantidad}."""
    per_shard = Counter()
    events = [build_event() for _ in range(total)]

    for start in range(0, total, MAX_BATCH):
        batch = events[start:start + MAX_BATCH]
        response = client.put_records(
            StreamName=stream_name,
            Records=[
                {
                    "Data": (json.dumps(event) + "\n").encode("utf-8"),
                    "PartitionKey": event["user_id"],
                }
                for event in batch
            ],
        )

        # put_records puede responder 200 con fallas individuales: hay que
        # revisar cada registro del resultado.
        failed = response["FailedRecordCount"]
        if failed:
            errors = {r.get("ErrorCode") for r in response["Records"] if "ErrorCode" in r}
            raise RuntimeError(f"{failed} registros fallaron en el lote: {errors}")

        for record in response["Records"]:
            per_shard[record["ShardId"]] += 1

    return per_shard


def print_table(per_shard, total):
    """Imprime la distribución por shard como tabla Markdown."""
    print("| ShardId | Registros | % |")
    print("|---|---|---|")
    for shard_id in sorted(per_shard):
        count = per_shard[shard_id]
        print(f"| {shard_id} | {count} | {count * 100 / total:.0f} % |")
    print(f"| **Total** | **{sum(per_shard.values())}** | 100 % |")


def main():
    parser = argparse.ArgumentParser(description="Productor simulado para Kinesis en LocalStack")
    parser.add_argument("--stream", default="dataplat-dev-events", help="Nombre del stream")
    parser.add_argument("--records", type=int, default=100, help="Cantidad de registros a enviar")
    args = parser.parse_args()

    per_shard = send_records(kinesis_client(), args.stream, args.records)
    print_table(per_shard, args.records)


if __name__ == "__main__":
    main()
