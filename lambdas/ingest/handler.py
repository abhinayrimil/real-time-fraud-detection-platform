"""SQS FIFO batch -> validate -> S3 raw zone (Parquet, idempotent key) ->
publish SNS.

FIFO per FINSEC-FRAUD-RT-01: the producer (payment gateway) sets
MessageDeduplicationId=$tx_id and MessageGroupId=user_id on send — that's
a producer-side contract, nothing to configure on the consumer side here.

Idempotency: the S3 key is deterministic from transaction_id, so SQS
redelivery after a partial failure (S3 written, Lambda died before SNS
publish) safely overwrites the same object instead of duplicating data.
A duplicate SNS publish on redelivery is fine as long as the downstream
feature-updater does an upsert (DynamoDB PutItem is naturally idempotent).

Raw zone is Parquet, not JSON, so the streaming job can read it directly
with `.format("parquet")`. boto3/pyarrow are imported lazily so this
module (and its self-check) still runs without them installed — only real
Lambda invocations need both.
"""

import json
import os
from datetime import datetime, timezone

REQUIRED_FIELDS = ("transaction_id", "user_id", "device_id", "amount", "timestamp")

RAW_BUCKET = os.environ.get("RAW_BUCKET", "")
SNS_TOPIC_ARN = os.environ.get("SNS_TOPIC_ARN", "")

_clients = {}


def get_clients():
    if not _clients:
        import boto3

        _clients["s3"] = boto3.client("s3")
        _clients["sns"] = boto3.client("sns")
    return _clients["s3"], _clients["sns"]


def validate_transaction(transaction: dict) -> bool:
    return all(field in transaction and transaction[field] not in (None, "") for field in REQUIRED_FIELDS)


def s3_key_for(transaction: dict) -> str:
    ts = datetime.fromisoformat(str(transaction["timestamp"]).replace("Z", "+00:00"))
    ts = ts.astimezone(timezone.utc)
    return f"date={ts:%Y-%m-%d}/hour={ts:%H}/{transaction['transaction_id']}.parquet"


def transaction_to_parquet_bytes(transaction: dict) -> bytes:
    import io

    import pyarrow as pa
    import pyarrow.parquet as pq

    table = pa.table(
        {
            "transaction_id": [transaction["transaction_id"]],
            "user_id": [transaction["user_id"]],
            "device_id": [transaction["device_id"]],
            "amount": [float(transaction["amount"])],
            "timestamp": [transaction["timestamp"]],
        }
    )
    buf = io.BytesIO()
    pq.write_table(table, buf)
    return buf.getvalue()


def lambda_handler(event, context):
    s3, sns = get_clients()
    processed, skipped = 0, 0

    for record in event.get("Records", []):
        transaction = json.loads(record["body"])

        if not validate_transaction(transaction):
            skipped += 1
            continue

        key = s3_key_for(transaction)
        s3.put_object(
            Bucket=RAW_BUCKET,
            Key=key,
            Body=transaction_to_parquet_bytes(transaction),
            ContentType="application/octet-stream",
        )

        sns.publish(
            TopicArn=SNS_TOPIC_ARN,
            Message=json.dumps({"transaction_id": transaction["transaction_id"], "s3_key": key}),
        )
        processed += 1

    return {"processed": processed, "skipped": skipped}


if __name__ == "__main__":
    fake_txn = {
        "transaction_id": "txn-123",
        "user_id": "user-1",
        "device_id": "device-1",
        "amount": 42.50,
        "timestamp": "2026-08-12T10:30:00Z",
    }
    assert validate_transaction(fake_txn)
    assert not validate_transaction({**fake_txn, "amount": None})
    key = s3_key_for(fake_txn)
    assert key == "date=2026-08-12/hour=10/txn-123.parquet", key

    try:
        parquet_bytes = transaction_to_parquet_bytes(fake_txn)
        assert parquet_bytes[:4] == b"PAR1", "not a valid parquet file"

        import io

        import pyarrow.parquet as pq

        table = pq.read_table(io.BytesIO(parquet_bytes))
        assert table.num_rows == 1
        assert table.column("transaction_id")[0].as_py() == "txn-123"
        print("ingest handler self-check passed (parquet round-trip):", key)
    except ImportError:
        print("pyarrow not installed — skipping parquet round-trip check (key logic verified above).")
