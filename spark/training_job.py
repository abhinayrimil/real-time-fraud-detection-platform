"""Nightly feature staging (Spark): read the S3 data lake (raw + processed
zones), build the training feature set via CTEs and window functions —
30-day user history percentiles, merchant chargeback risk — and write the
result to S3 as Parquet for spark/train_model.py to train against.

Per FINSEC-FRAUD-RT-01. The merchant join is skewed by high-volume
merchants, so it goes through spark/salting.py's salted_join instead of a
plain join. Model training itself lives in train_model.py, not here — this
file only does the Spark-side SQL/feature engineering; training is plain
pandas + native XGBoost (see train_model.py for why).
"""

import argparse
import sys

USER_HISTORY_SQL = """
WITH UserHistoricalStats AS (
    SELECT
        user_id,
        COUNT(transaction_id) as total_tx_30d,
        AVG(amount) as avg_tx_amount_30d,
        percentile_approx(amount, 0.90) as p90_amount_30d
    FROM transactions
    WHERE event_date >= date_sub(current_date(), 30)
    GROUP BY user_id
)
SELECT * FROM UserHistoricalStats
"""

MERCHANT_RISK_SQL = """
WITH MerchantRiskProfile AS (
    SELECT
        merchant_id,
        SUM(CASE WHEN is_chargeback THEN 1 ELSE 0 END) / COUNT(*) as chargeback_rate
    FROM merchants
    GROUP BY merchant_id
)
SELECT * FROM MerchantRiskProfile
"""

FEATURE_ASSEMBLY_SQL = """
SELECT
    t.transaction_id,
    t.user_id,
    t.merchant_id,
    t.amount,
    COALESCE(u.avg_tx_amount_30d, 0) as user_avg_amount_30d,
    CASE
        WHEN t.amount > u.p90_amount_30d THEN 1
        ELSE 0
    END as is_above_p90
FROM raw_landing t
LEFT JOIN user_historical_stats u ON t.user_id = u.user_id
"""


def build_user_historical_stats(spark, transactions_df):
    """Pure-ish transform: 30-day per-user history (count, avg, p90).
    Separated from I/O so the SQL itself is testable."""
    transactions_df.createOrReplaceTempView("transactions")
    return spark.sql(USER_HISTORY_SQL)


def build_merchant_risk_profile(spark, merchants_df):
    """Pure-ish transform: merchant chargeback rate."""
    merchants_df.createOrReplaceTempView("merchants")
    return spark.sql(MERCHANT_RISK_SQL)


def build_feature_set(spark, raw_landing_df, user_historical_stats_df, merchant_risk_df):
    """Assembles the final training feature set: raw transactions joined
    against user history (plain join, not skewed) and merchant risk
    (salted join, skewed by high-volume merchants)."""
    from salting import salted_join

    raw_landing_df.createOrReplaceTempView("raw_landing")
    user_historical_stats_df.createOrReplaceTempView("user_historical_stats")
    assembled = spark.sql(FEATURE_ASSEMBLY_SQL)

    return salted_join(assembled, merchant_risk_df, "merchant_id").fillna({"chargeback_rate": 0})


def main(raw_bucket, processed_bucket, model_bucket):
    from pyspark.sql import SparkSession

    spark = SparkSession.builder.appName("nightly-feature-job").getOrCreate()

    transactions_df = spark.read.parquet(f"s3://{processed_bucket}/processed/transactions/")
    merchants_df = spark.read.parquet(f"s3://{processed_bucket}/processed/merchants/")
    raw_landing_df = spark.read.parquet(f"s3://{raw_bucket}/")

    user_historical_stats_df = build_user_historical_stats(spark, transactions_df)
    merchant_risk_df = build_merchant_risk_profile(spark, merchants_df)
    feature_set = build_feature_set(spark, raw_landing_df, user_historical_stats_df, merchant_risk_df)

    feature_set.write.mode("overwrite").parquet(f"s3://{processed_bucket}/training_features/")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--raw-bucket")
    parser.add_argument("--processed-bucket")
    parser.add_argument("--model-bucket")
    args, _ = parser.parse_known_args()

    if args.raw_bucket and args.processed_bucket and args.model_bucket:
        main(args.raw_bucket, args.processed_bucket, args.model_bucket)
        sys.exit(0)

    # Self-check: exercise the staging SQL against tiny in-memory frames.
    try:
        from pyspark.sql import SparkSession

        spark = SparkSession.builder.master("local[1]").appName("selfcheck").getOrCreate()

        txns = spark.createDataFrame(
            [("txn-1", "u1", 100.0, "2026-08-01")],
            ["transaction_id", "user_id", "amount", "event_date"],
        )
        stats = build_user_historical_stats(spark, txns)
        assert "p90_amount_30d" in stats.columns

        merchants = spark.createDataFrame([("m1", True), ("m1", False)], ["merchant_id", "is_chargeback"])
        risk = build_merchant_risk_profile(spark, merchants)
        assert "chargeback_rate" in risk.columns

        raw = spark.createDataFrame(
            [("txn-1", "u1", "m1", 100.0)],
            ["transaction_id", "user_id", "merchant_id", "amount"],
        )
        feature_set = build_feature_set(spark, raw, stats, risk)
        assert "is_above_p90" in feature_set.columns
        assert "chargeback_rate" in feature_set.columns
        print("training_job self-check passed:", feature_set.columns)
        spark.stop()
    except ImportError:
        print("pyspark not installed — skipping runtime self-check (SQL text only).")
        assert "percentile_approx" in USER_HISTORY_SQL
        assert "chargeback_rate" in MERCHANT_RISK_SQL
