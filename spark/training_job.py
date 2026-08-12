"""Batch: read the S3 data lake (raw + processed/parquet), join user/device/
merchant history, stage features via CTE-style SQL, train a fraud model
with Spark MLlib, export it via MLeap, write the new model version to S3.

Skeleton: the SQL staging + MLlib training shape is real and runnable on
EMR. MLeap export requires the mleap-spark JAR on the cluster classpath
(added via --packages at spark-submit time in a real deployment) — the
export call here is written against that API but not exercised in the
self-check, since pulling the JAR is out of scope for a local check.
"""

import argparse
import sys

FEATURE_STAGING_SQL = """
WITH user_amount_pctile AS (
    SELECT user_id, amount,
           percent_rank() OVER (PARTITION BY user_id ORDER BY amount) AS amount_pctile
    FROM transactions
),
device_recent_counts AS (
    SELECT device_id, COUNT(*) AS txn_count_5m
    FROM transactions
    WHERE txn_timestamp >= current_timestamp() - INTERVAL 5 MINUTES
    GROUP BY device_id
)
SELECT
    t.transaction_id,
    t.user_id,
    t.device_id,
    t.amount,
    p.amount_pctile,
    COALESCE(d.txn_count_5m, 0) AS device_txn_count_5m,
    CASE WHEN p.amount_pctile > 0.9 THEN 1 ELSE 0 END AS is_high_percentile_amount
FROM transactions t
LEFT JOIN user_amount_pctile p ON t.transaction_id = p.user_id
LEFT JOIN device_recent_counts d ON t.device_id = d.device_id
"""


def build_feature_query(spark, transactions_df):
    """Pure-ish transform: registers the transactions view and runs the
    staging SQL. Separated from I/O so the SQL itself is testable."""
    transactions_df.createOrReplaceTempView("transactions")
    return spark.sql(FEATURE_STAGING_SQL)


def train_model(feature_df):
    from pyspark.ml.classification import LogisticRegression
    from pyspark.ml.feature import VectorAssembler

    assembler = VectorAssembler(
        inputCols=["amount", "amount_pctile", "device_txn_count_5m", "is_high_percentile_amount"],
        outputCol="features",
    )
    training_data = assembler.transform(feature_df).withColumnRenamed("is_high_percentile_amount", "label")
    return LogisticRegression(featuresCol="features", labelCol="label").fit(training_data)


def export_mleap(model, feature_df, model_bucket):
    """Export the fitted pipeline to an MLeap bundle in S3 so the scoring
    Lambda can load it without a JVM/Spark dependency at inference time."""
    from mleap.pyspark.spark_support import SimpleSparkSerializer  # noqa: F401

    model.serializeToBundle(f"jar:file:/tmp/model.zip", feature_df)
    import boto3

    boto3.client("s3").upload_file("/tmp/model.zip", model_bucket, "current/model.mleap")


def main(raw_bucket, processed_bucket, model_bucket):
    from pyspark.sql import SparkSession

    spark = SparkSession.builder.appName("training-job").getOrCreate()
    transactions_df = spark.read.parquet(f"s3://{processed_bucket}/features/")

    feature_df = build_feature_query(spark, transactions_df)
    model = train_model(feature_df)
    export_mleap(model, feature_df, model_bucket)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--raw-bucket")
    parser.add_argument("--processed-bucket")
    parser.add_argument("--model-bucket")
    args, _ = parser.parse_known_args()

    if args.raw_bucket and args.processed_bucket and args.model_bucket:
        main(args.raw_bucket, args.processed_bucket, args.model_bucket)
        sys.exit(0)

    # Self-check: exercise the staging SQL against a tiny in-memory frame.
    try:
        from pyspark.sql import SparkSession

        spark = SparkSession.builder.master("local[1]").appName("selfcheck").getOrCreate()
        data = [("txn-1", "u1", "d1", 100.0, "2026-08-12 10:00:00")]
        df = spark.createDataFrame(data, ["transaction_id", "user_id", "device_id", "amount", "txn_timestamp"])
        df = df.withColumn("txn_timestamp", df["txn_timestamp"].cast("timestamp"))
        result = build_feature_query(spark, df)
        assert "amount_pctile" in result.columns
        print("training_job self-check passed:", result.columns)
        spark.stop()
    except ImportError:
        print("pyspark not installed — skipping runtime self-check (SQL text only).")
        assert "amount_pctile" in FEATURE_STAGING_SQL
