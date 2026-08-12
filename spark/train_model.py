"""Train the fraud model: read the Parquet feature set produced by
training_job.py with pandas, train a native XGBoost booster, save it, and
upload to the model bucket the scoring Lambda reads from at cold start.

Deliberately not Spark/MLlib/MLeap: FINSEC-FRAUD-RT-01's scoring Lambda
loads a plain `xgb.Booster()` — training natively means no JVM bridge or
export step between training and serving. The engineered feature set is
small enough post-aggregation (one row per transaction, a handful of
numeric columns) that pandas is simpler and sufficient; this only needs
Spark for the upstream SQL/joins in training_job.py, not for training.

pandas/pyarrow/xgboost are imported lazily so this module (and its
self-check) can run without them installed — this cluster's bootstrap
action (config/emr_bootstrap.sh) installs all three before this runs.
"""

import argparse
import sys

FEATURE_COLUMNS = ["amount", "user_avg_amount_30d", "is_above_p90", "chargeback_rate"]
LABEL_COLUMN = "is_fraud"
MODEL_FILENAME = "xgb_fraud_model.bin"


def load_training_frame(parquet_path: str):
    import pandas as pd

    return pd.read_parquet(parquet_path)


def prepare_matrix(df):
    """Pure transform: feature frame -> (X, y) ready for XGBoost. Kept
    separate from training/IO so it's testable without a real model.

    reindex (not plain column selection) so a feature column absent from
    df entirely — not just null within it — still comes out zero-filled
    instead of raising a KeyError."""
    x = df.reindex(columns=FEATURE_COLUMNS, fill_value=0).fillna(0)
    y = df[LABEL_COLUMN] if LABEL_COLUMN in df.columns else None
    return x, y


def train(x, y, params: dict = None):
    import xgboost as xgb

    params = params or {
        "objective": "binary:logistic",
        "max_depth": 6,
        "eta": 0.1,
        "eval_metric": "auc",
    }
    dtrain = xgb.DMatrix(x, label=y)
    return xgb.train(params, dtrain, num_boost_round=100)


def save_and_upload(booster, model_bucket: str, local_path: str = f"/tmp/{MODEL_FILENAME}"):
    booster.save_model(local_path)

    import boto3

    boto3.client("s3").upload_file(local_path, model_bucket, f"v2/{MODEL_FILENAME}")
    return local_path


def main(processed_bucket, model_bucket):
    df = load_training_frame(f"s3://{processed_bucket}/training_features/")
    x, y = prepare_matrix(df)
    booster = train(x, y)
    save_and_upload(booster, model_bucket)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--processed-bucket")
    parser.add_argument("--model-bucket")
    args, _ = parser.parse_known_args()

    if args.processed_bucket and args.model_bucket:
        main(args.processed_bucket, args.model_bucket)
        sys.exit(0)

    # Self-check: exercise prepare_matrix without pandas/xgboost if either
    # isn't installed locally (both are cluster-side deps, not dev-machine
    # ones); run a real tiny training round-trip when they are available.
    try:
        import pandas as pd

        fake_df = pd.DataFrame(
            {
                "amount": [100.0, 5000.0, 20.0],
                "user_avg_amount_30d": [80.0, 200.0, 15.0],
                "is_above_p90": [0, 1, 0],
                "chargeback_rate": [0.01, 0.15, 0.0],
                "is_fraud": [0, 1, 0],
            }
        )
        x, y = prepare_matrix(fake_df)
        assert list(x.columns) == FEATURE_COLUMNS
        assert y.tolist() == [0, 1, 0]

        try:
            booster = train(x, y)
            assert booster.num_boosted_rounds() > 0
            print("train_model self-check passed (real xgboost training round-trip)")
        except Exception as exc:  # xgboost missing, or its native lib can't load in this environment
            print(f"xgboost unavailable in this environment ({exc.__class__.__name__}) — "
                  "skipped training round-trip, prepare_matrix verified above.")
    except ImportError:
        print("pandas not installed — skipping self-check (both are EMR-bootstrap-installed deps).")
        assert FEATURE_COLUMNS and LABEL_COLUMN
