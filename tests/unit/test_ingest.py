import pytest

from conftest import load_module

ingest = load_module("ingest_handler", "lambdas/ingest/handler.py")


def test_validate_transaction_accepts_complete_payload():
    txn = {
        "transaction_id": "txn-1",
        "user_id": "u1",
        "device_id": "d1",
        "amount": 10.0,
        "timestamp": "2026-08-12T10:00:00Z",
    }
    assert ingest.validate_transaction(txn) is True


def test_validate_transaction_rejects_missing_field():
    txn = {"transaction_id": "txn-1", "user_id": "u1", "device_id": "d1", "amount": 10.0}
    assert ingest.validate_transaction(txn) is False


def test_validate_transaction_rejects_empty_value():
    txn = {
        "transaction_id": "txn-1",
        "user_id": "",
        "device_id": "d1",
        "amount": 10.0,
        "timestamp": "2026-08-12T10:00:00Z",
    }
    assert ingest.validate_transaction(txn) is False


def test_s3_key_is_deterministic_and_partitioned_by_date_hour():
    txn = {"transaction_id": "txn-123", "timestamp": "2026-08-12T10:30:00Z"}
    key = ingest.s3_key_for(txn)
    assert key == "date=2026-08-12/hour=10/txn-123.parquet"


def test_s3_key_stable_across_calls():
    txn = {"transaction_id": "txn-123", "timestamp": "2026-08-12T10:30:00Z"}
    assert ingest.s3_key_for(txn) == ingest.s3_key_for(txn)


def test_transaction_to_parquet_round_trips(tmp_path):
    import io

    pyarrow_pq = pytest.importorskip("pyarrow.parquet")

    txn = {
        "transaction_id": "txn-123",
        "user_id": "u1",
        "device_id": "d1",
        "amount": 42.5,
        "timestamp": "2026-08-12T10:30:00Z",
    }
    data = ingest.transaction_to_parquet_bytes(txn)
    assert data[:4] == b"PAR1"

    table = pyarrow_pq.read_table(io.BytesIO(data))
    assert table.num_rows == 1
    assert table.column("transaction_id")[0].as_py() == "txn-123"
