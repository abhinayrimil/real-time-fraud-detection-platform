import time

from conftest import load_module

feature_updater = load_module("feature_updater_handler", "lambdas/feature_updater/handler.py")


def test_build_feature_item_key_schema():
    txn = {
        "transaction_id": "txn-1",
        "user_id": "usr_99812",
        "device_id": "dev_4412",
        "amount": 42.5,
        "timestamp": "2026-08-12T10:00:00Z",
    }
    item = feature_updater.build_feature_item(txn)
    assert item["PK"] == "ENTITY#USER#usr_99812"
    assert item["SK"] == "AGG_REALTIME_V1"


def test_build_feature_item_ttl_in_the_future():
    txn = {
        "transaction_id": "txn-1",
        "user_id": "usr_1",
        "device_id": "dev_1",
        "amount": 10.0,
        "timestamp": "2026-08-12T10:00:00Z",
    }
    item = feature_updater.build_feature_item(txn)
    assert item["ttl"] > time.time()
