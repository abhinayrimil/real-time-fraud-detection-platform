"""SNS-triggered -> fetch the raw transaction from S3 -> upsert DynamoDB
feature item.

Item shape and key schema follow FINSEC-FRAUD-RT-01's FraudFeatureStore
design: PK = ENTITY#USER#{user_id}, SK = AGG_REALTIME_V1. Upsert is a
PutItem of the *latest known* attributes for the entity, not an
incrementing counter — that keeps it naturally idempotent under duplicate
SNS delivery (see lambdas/ingest/handler.py, which is idempotent under
FIFO SQS redelivery for the same reason). Windowed aggregates
(tx_count_5m, tx_sum_amount_5m, etc.) are computed by the streaming Spark
job, not here; this Lambda exists to keep the feature store fresh for
entities with no active stream window yet (e.g. a brand-new device).

boto3 clients are created lazily so this module (and its self-check) can be
imported/run without boto3 installed.
"""

import json
import os
import time

FEATURES_TABLE = os.environ.get("FEATURES_TABLE", "")
FEATURE_TTL_SECONDS = 24 * 60 * 60
FEATURE_SET = "AGG_REALTIME_V1"

_clients = {}


def get_clients():
    if not _clients:
        import boto3

        _clients["s3"] = boto3.client("s3")
        _clients["dynamodb"] = boto3.resource("dynamodb")
    return _clients["s3"], _clients["dynamodb"]


def build_feature_item(transaction: dict) -> dict:
    return {
        "PK": f"ENTITY#USER#{transaction['user_id']}",
        "SK": FEATURE_SET,
        "device_id": transaction["device_id"],
        "tx_count_5m": 1,
        "tx_sum_amount_5m": str(transaction["amount"]),
        "last_transaction_id": transaction["transaction_id"],
        "last_updated_timestamp": int(time.time()),
        "ttl": int(time.time()) + FEATURE_TTL_SECONDS,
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
        "user_id": "usr_99812",
        "device_id": "dev_4412",
        "amount": 42.50,
        "timestamp": "2026-08-12T10:30:00Z",
    }
    item = build_feature_item(fake_txn)
    assert item["PK"] == "ENTITY#USER#usr_99812", item["PK"]
    assert item["SK"] == "AGG_REALTIME_V1"
    assert item["ttl"] > time.time()
    print("feature_updater handler self-check passed:", item)
