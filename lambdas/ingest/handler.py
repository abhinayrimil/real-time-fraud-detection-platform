"""SQS batch -> validate -> S3 raw zone (idempotent key) -> publish SNS.

Idempotency: the S3 key is deterministic from transaction_id, so SQS
redelivery after a partial failure (S3 written, Lambda died before SNS
publish) safely overwrites the same object instead of duplicating data.
A duplicate SNS publish on redelivery is fine as long as the downstream
feature-updater does an upsert (DynamoDB PutItem is naturally idempotent).

boto3 clients are created lazily so this module (and its self-check) can be
imported/run without boto3 installed — only real Lambda invocations need it.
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
    return f"date={ts:%Y-%m-%d}/hour={ts:%H}/{transaction['transaction_id']}.json"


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
            Body=json.dumps(transaction).encode("utf-8"),
            ContentType="application/json",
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
    assert key == "date=2026-08-12/hour=10/txn-123.json", key
    print("ingest handler self-check passed:", key)
