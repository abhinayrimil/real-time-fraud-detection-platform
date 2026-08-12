"""SNS-triggered -> fetch the raw transaction from S3 -> upsert DynamoDB
feature item.

Upsert is a PutItem of the *latest known* attributes for the entity, not an
incrementing counter — that keeps it naturally idempotent under duplicate
SNS delivery (see lambdas/ingest/handler.py). Windowed aggregates (rolling
counts, sums) are computed by the streaming Spark job, not here; this Lambda
exists to keep the feature store fresh for entities with no active stream
window yet (e.g. a brand-new device).

boto3 clients are created lazily so this module (and its self-check) can be
imported/run without boto3 installed.
"""

import json
import os
import time

FEATURES_TABLE = os.environ.get("FEATURES_TABLE", "")
FEATURE_TTL_SECONDS = 24 * 60 * 60

_clients = {}


def get_clients():
    if not _clients:
        import boto3

        _clients["s3"] = boto3.client("s3")
        _clients["dynamodb"] = boto3.resource("dynamodb")
    return _clients["s3"], _clients["dynamodb"]


def build_feature_item(transaction: dict, window: str = "latest") -> dict:
    return {
        "entity_id": transaction["user_id"],
        "window": window,
        "device_id": transaction["device_id"],
        "last_amount": str(transaction["amount"]),
        "last_transaction_id": transaction["transaction_id"],
        "last_transaction_ts": transaction["timestamp"],
        "expires_at": int(time.time()) + FEATURE_TTL_SECONDS,
    }


def lambda_handler(event, context):
    s3, dynamodb = get_clients()
    table = dynamodb.Table(FEATURES_TABLE)
    updated = 0

    for record in event.get("Records", []):
        notification = json.loads(record["Sns"]["Message"])
        bucket = notification.get("bucket") or os.environ.get("RAW_BUCKET", "")
        obj = s3.get_object(Bucket=bucket, Key=notification["s3_key"])
        transaction = json.loads(obj["Body"].read())

        table.put_item(Item=build_feature_item(transaction))
        updated += 1

    return {"updated": updated}


if __name__ == "__main__":
    fake_txn = {
        "transaction_id": "txn-123",
        "user_id": "user-1",
        "device_id": "device-1",
        "amount": 42.50,
        "timestamp": "2026-08-12T10:30:00Z",
    }
    item = build_feature_item(fake_txn)
    assert item["entity_id"] == "user-1"
    assert item["window"] == "latest"
    assert item["expires_at"] > time.time()
    print("feature_updater handler self-check passed:", item)
