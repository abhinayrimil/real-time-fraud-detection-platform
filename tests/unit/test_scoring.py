import json

from conftest import load_module

scoring = load_module("scoring_handler", "lambdas/scoring/handler.py")


def test_build_feature_vector_shape_and_order():
    vector = scoring.build_feature_vector(99.0, {"tx_count_5m": "4", "tx_sum_amount_5m": "1250.50"})
    assert vector.shape == (1, 3)
    assert vector[0][0] == 99.0
    assert vector[0][1] == 4.0
    assert vector[0][2] == 1250.50


def test_build_feature_vector_defaults_missing_features_to_zero():
    vector = scoring.build_feature_vector(10.0, {})
    assert vector[0][1] == 0.0
    assert vector[0][2] == 0.0


def test_circuit_breaker_on_malformed_event():
    result = scoring.lambda_handler({"body": "not json"}, None)
    assert result["statusCode"] == 200
    assert json.loads(result["body"])["decision"] == "REVIEW"


def test_circuit_breaker_on_missing_required_field():
    result = scoring.lambda_handler({"body": json.dumps({"user_id": "u1"})}, None)  # no transaction_id/amount
    assert result["statusCode"] == 200
    assert json.loads(result["body"])["decision"] == "REVIEW"
