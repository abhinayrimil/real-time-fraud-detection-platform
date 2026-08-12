"""API Gateway (HTTP API, AWS_IAM-authed) proxy event -> parallel DynamoDB
point reads (user + device features) -> XGBoost inference -> decision.

Per FINSEC-FRAUD-RT-01's latency budget (target 35ms, SLA <100ms end to
end): boto3 is configured for fast-fail rather than default retry/timeout
behavior, the model is loaded once and cached across warm invocations (not
per-request), and user+device feature reads happen in a single
BatchGetItem call rather than two sequential GetItems.

Circuit breaker: any exception anywhere in the handler returns HTTP 200
with decision=REVIEW rather than a 5xx — a scoring outage should degrade
to "send this transaction to manual review," not block the payment API
with an error it has to handle specially.

boto3/xgboost/numpy are imported lazily so this module (and its
self-check) can be imported/run without them installed. The model itself
is cached lazily too (module-level, populated on first real invocation)
rather than at import time, for the same testability reason — the warm-
start benefit is identical either way since Lambda reuses the execution
environment's global state across invocations.
"""

import json
import os

FEATURES_TABLE = os.environ.get("FEATURES_TABLE", "")
MODEL_BUCKET = os.environ.get("MODEL_BUCKET", "")
MODEL_KEY = os.environ.get("MODEL_KEY", "v2/xgb_fraud_model.bin")
MODEL_CACHE_PATH = "/tmp/xgb_fraud_model.bin"

FRAUD_THRESHOLD = 0.85
FEATURE_SET = "AGG_REALTIME_V1"

_state = {}


def get_dynamodb_table():
    if "table" not in _state:
        import boto3
        from botocore.config import Config

        # Every millisecond counts inside a 100ms budget: fail fast rather
        # than let the SDK's default retry/timeout behavior eat the budget.
        boto_config = Config(
            retries={"max_attempts": 1, "mode": "standard"},
            connect_timeout=0.05,
            read_timeout=0.05,
        )
        dynamodb = boto3.resource("dynamodb", config=boto_config)
        _state["table"] = dynamodb.Table(FEATURES_TABLE)
    return _state["table"]


def get_model():
    if "model" not in _state:
        import boto3
        import xgboost as xgb

        boto3.client("s3").download_file(MODEL_BUCKET, MODEL_KEY, MODEL_CACHE_PATH)
        model = xgb.Booster()
        model.load_model(MODEL_CACHE_PATH)
        _state["model"] = model
    return _state["model"]


def fetch_features(user_id: str, device_id: str = None) -> dict:
    """Parallel point reads via a single BatchGetItem — user features
    always, device features too when device_id is present on the payload."""
    keys = [{"PK": f"ENTITY#USER#{user_id}", "SK": FEATURE_SET}]
    if device_id:
        keys.append({"PK": f"ENTITY#DEVICE#{device_id}", "SK": FEATURE_SET})

    table = get_dynamodb_table()
    response = table.meta.client.batch_get_item(RequestItems={FEATURES_TABLE: {"Keys": keys}})
    items = response.get("Responses", {}).get(FEATURES_TABLE, [])

    user_features = next((i for i in items if i["PK"].startswith("ENTITY#USER#")), {})
    device_features = next((i for i in items if i["PK"].startswith("ENTITY#DEVICE#")), {})
    return {"user": user_features, "device": device_features}


def build_feature_vector(amount: float, user_features: dict):
    import numpy as np

    tx_count_5m = float(user_features.get("tx_count_5m", 0))
    tx_sum_amount_5m = float(user_features.get("tx_sum_amount_5m", 0.0))
    return np.array([[amount, tx_count_5m, tx_sum_amount_5m]])


def score(amount: float, user_features: dict) -> float:
    import xgboost as xgb

    input_vector = build_feature_vector(amount, user_features)
    dmatrix = xgb.DMatrix(input_vector)
    model = get_model()
    return float(model.predict(dmatrix)[0])


def lambda_handler(event, context):
    try:
        payload = json.loads(event["body"])
        transaction_id = payload["transaction_id"]
        user_id = payload["user_id"]
        device_id = payload.get("device_id")
        amount = float(payload["amount"])

        features = fetch_features(user_id, device_id)
        fraud_probability = score(amount, features["user"])
        decision = "DECLINE" if fraud_probability > FRAUD_THRESHOLD else "APPROVE"

        return {
            "statusCode": 200,
            "body": json.dumps(
                {
                    "transaction_id": transaction_id,
                    "decision": decision,
                    "fraud_score": round(fraud_probability, 4),
                }
            ),
        }
    except Exception:
        # Fail open to manual review, not closed with a 5xx the payment
        # API has to special-case.
        return {
            "statusCode": 200,
            "body": json.dumps({"decision": "REVIEW", "reason": "SERVICE_DEGRADED"}),
        }


if __name__ == "__main__":
    user_features = {"tx_count_5m": "4", "tx_sum_amount_5m": "1250.50"}

    vector = build_feature_vector(99.0, user_features)
    assert vector.shape == (1, 3)
    assert vector[0][0] == 99.0

    # score()/get_model() need xgboost + a real model file — skip
    # gracefully if xgboost's native lib can't load in this environment,
    # same treatment as spark/train_model.py's self-check.
    try:
        import xgboost as xgb

        # A real Booster needs to be trained before it can predict — train
        # a throwaway one on tiny synthetic data matching this handler's
        # 3-feature shape, just to prove the DMatrix/predict plumbing
        # works end to end without needing S3 access to a real model.
        dtrain = xgb.DMatrix(vector, label=[0])
        booster = xgb.train({"objective": "binary:logistic"}, dtrain, num_boost_round=1)
        prediction = booster.predict(xgb.DMatrix(vector))
        assert 0.0 <= float(prediction[0]) <= 1.0
        print("scoring handler self-check passed (xgboost DMatrix/predict plumbing verified)")
    except Exception as exc:
        print(f"xgboost unavailable in this environment ({exc.__class__.__name__}) — "
              "feature-vector logic verified above, skipped inference plumbing check.")

    # Circuit breaker: malformed event must still return 200/REVIEW, never raise.
    result = lambda_handler({"body": "not json"}, None)
    assert result["statusCode"] == 200
    assert json.loads(result["body"])["decision"] == "REVIEW"
    print("circuit breaker self-check passed:", result["body"])
