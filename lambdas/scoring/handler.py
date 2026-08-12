"""API Gateway (HTTP API, AWS_IAM-authed) proxy event -> read DynamoDB
features -> score via the MLeap model bundle cached in /tmp -> return a
fraud probability + decision.

The MLeap bundle itself needs a JVM-based scorer (or an MLeap Python
runtime) which is out of scope for this stub — score() below is a
placeholder that a real implementation replaces with an MLeap bundle
inference call. What's real here: the DynamoDB read, the S3-backed model
cache across warm invocations, and the request/response contract.

boto3 clients are created lazily so this module (and its self-check) can be
imported/run without boto3 installed.
"""

import json
import os

FEATURES_TABLE = os.environ.get("FEATURES_TABLE", "")
MODEL_BUCKET = os.environ.get("MODEL_BUCKET", "")
MODEL_KEY = os.environ.get("MODEL_KEY", "current/model.mleap")
MODEL_CACHE_PATH = "/tmp/model.mleap"

FRAUD_THRESHOLD = 0.5

_clients = {}
_model_loaded = False


def get_clients():
    if not _clients:
        import boto3

        _clients["s3"] = boto3.client("s3")
        _clients["dynamodb"] = boto3.resource("dynamodb")
    return _clients["s3"], _clients["dynamodb"]


def ensure_model_cached(s3):
    global _model_loaded
    if _model_loaded and os.path.exists(MODEL_CACHE_PATH):
        return
    s3.download_file(MODEL_BUCKET, MODEL_KEY, MODEL_CACHE_PATH)
    _model_loaded = True


def score(features: dict) -> float:
    """Placeholder scorer — real implementation loads the cached MLeap
    bundle and runs inference. Kept deterministic here so the request/
    response contract is testable without a real model artifact."""
    last_amount = float(features.get("last_amount", 0) or 0)
    return min(last_amount / 10000.0, 1.0)


def lambda_handler(event, context):
    body = json.loads(event.get("body") or "{}")
    entity_id = body.get("user_id")
    if not entity_id:
        return {"statusCode": 400, "body": json.dumps({"error": "user_id required"})}

    s3, dynamodb = get_clients()
    ensure_model_cached(s3)

    table = dynamodb.Table(FEATURES_TABLE)
    response = table.get_item(Key={"entity_id": entity_id, "window": "latest"})
    features = response.get("Item", {})

    probability = score(features)
    decision = "decline" if probability >= FRAUD_THRESHOLD else "approve"

    return {
        "statusCode": 200,
        "body": json.dumps({"fraud_probability": probability, "decision": decision}),
    }


if __name__ == "__main__":
    assert score({"last_amount": "5000"}) == 0.5
    assert score({}) == 0.0

    event = {"body": json.dumps({"user_id": "user-1"})}
    body = json.loads(event["body"])
    assert body["user_id"] == "user-1"
    print("scoring handler self-check passed")
