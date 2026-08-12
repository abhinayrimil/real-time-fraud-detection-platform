import pytest

from conftest import load_module

pytest.importorskip("pandas")

train_model = load_module("train_model", "spark/train_model.py")


def test_prepare_matrix_selects_expected_columns():
    import pandas as pd

    df = pd.DataFrame(
        {
            "amount": [100.0],
            "user_avg_amount_30d": [80.0],
            "is_above_p90": [0],
            "chargeback_rate": [0.01],
            "is_fraud": [0],
        }
    )
    x, y = train_model.prepare_matrix(df)
    assert list(x.columns) == train_model.FEATURE_COLUMNS
    assert y.tolist() == [0]


def test_prepare_matrix_fills_missing_features_with_zero():
    import pandas as pd

    df = pd.DataFrame({"amount": [50.0], "is_fraud": [1]})  # missing the other feature columns
    x, _ = train_model.prepare_matrix(df)
    assert x["user_avg_amount_30d"].tolist() == [0]
    assert x["chargeback_rate"].tolist() == [0]


def test_prepare_matrix_handles_missing_label_column():
    import pandas as pd

    df = pd.DataFrame({"amount": [50.0], "user_avg_amount_30d": [0], "is_above_p90": [0], "chargeback_rate": [0]})
    _, y = train_model.prepare_matrix(df)
    assert y is None
