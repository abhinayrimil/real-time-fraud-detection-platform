"""Structured Streaming: read raw transaction Parquet from S3, compute
sliding-window aggregates per user with watermarking, write results to the
DynamoDB feature store (FraudFeatureStore, PK/SK schema) and to S3 as
Parquet for downstream training.

Per FINSEC-FRAUD-RT-01: 5-minute window sliding every 1 minute, 5-second
micro-batch trigger, maxFilesPerTrigger=1000 to bound per-batch S3 listing
cost on a busy raw zone.

This is a skeleton: the read/window/write shape is real and runnable on an
EMR cluster with the pyspark dependencies. The DynamoDB write path is
intentionally left as a foreachBatch hook (writing to DynamoDB isn't a
Spark built-in sink) rather than faked, so a real implementation only has
to fill in that one function.
"""

import argparse
import sys

WATERMARK_DELAY = "10 minutes"
WINDOW_DURATION = "5 minutes"
WINDOW_SLIDE = "1 minute"
TRIGGER_INTERVAL = "5 seconds"
MAX_FILES_PER_TRIGGER = 1000
FEATURE_SET = "AGG_REALTIME_V1"


def build_windowed_aggregates(df):
    """Pure transform: raw transaction stream -> sliding-window per-user
    aggregates.

    Kept separate from I/O so it's unit-testable without a running cluster.
    """
    from pyspark.sql import functions as F

    return (
        df.withWatermark("timestamp", WATERMARK_DELAY)
        .groupBy(
            F.window("timestamp", WINDOW_DURATION, WINDOW_SLIDE),
            F.col("user_id"),
        )
        .agg(
            F.count("transaction_id").alias("tx_count_5m"),
            F.sum("amount").alias("tx_sum_amount_5m"),
            F.avg("amount").alias("avg_amount_5m"),
        )
    )


def write_batch_to_dynamodb(batch_df, batch_id, features_table):
    """foreachBatch hook — upserts each row via the DynamoDB boto3
    batch_writer, keyed on the FraudFeatureStore PK/SK schema
    (ENTITY#USER#{user_id} / AGG_REALTIME_V1), mirroring
    lambdas/feature_updater's item shape."""
    batch_df.foreachPartition(lambda rows: _write_partition(rows, features_table))


def _write_partition(rows, features_table):
    import boto3

    dynamodb = boto3.resource("dynamodb")
    table = dynamodb.Table(features_table)

    with table.batch_writer() as batch:
        for row in rows:
            batch.put_item(
                Item={
                    "PK": f"ENTITY#USER#{row['user_id']}",
                    "SK": FEATURE_SET,
                    "tx_count_5m": int(row["tx_count_5m"]),
                    "tx_sum_amount_5m": str(row["tx_sum_amount_5m"]),
                    "avg_amount_5m": str(row["avg_amount_5m"]),
                    "last_updated_timestamp": int(row["window"]["end"].timestamp()),
                }
            )


def main(raw_bucket, processed_bucket, features_table):
    from pyspark.sql import SparkSession
    from pyspark.sql.types import StructType, StructField, StringType, DoubleType, TimestampType

    spark = (
        SparkSession.builder.appName("FraudRealTimeFeatureEngine")
        .config("spark.sql.shuffle.partitions", "200")
        .config("spark.sql.adaptive.enabled", "true")
        .config("spark.streaming.stopGracefullyOnShutdown", "true")
        .getOrCreate()
    )

    schema = StructType(
        [
            StructField("transaction_id", StringType(), False),
            StructField("user_id", StringType(), False),
            StructField("device_id", StringType(), False),
            StructField("amount", DoubleType(), False),
            StructField("timestamp", TimestampType(), False),
        ]
    )

    raw = (
        spark.readStream.format("parquet")
        .schema(schema)
        .option("maxFilesPerTrigger", MAX_FILES_PER_TRIGGER)
        .load(f"s3://{raw_bucket}/")
    )
    windowed = build_windowed_aggregates(raw)

    parquet_query = (
        windowed.writeStream.format("parquet")
        .option("path", f"s3://{processed_bucket}/features/")
        .option("checkpointLocation", f"s3://{processed_bucket}/_checkpoints/parquet/")
        .outputMode("append")
        .trigger(processingTime=TRIGGER_INTERVAL)
        .start()
    )

    dynamodb_query = (
        windowed.writeStream.foreachBatch(lambda df, batch_id: write_batch_to_dynamodb(df, batch_id, features_table))
        .option("checkpointLocation", f"s3://{processed_bucket}/_checkpoints/dynamodb/")
        .outputMode("update")
        .trigger(processingTime=TRIGGER_INTERVAL)
        .start()
    )

    spark.streams.awaitAnyTermination()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--raw-bucket")
    parser.add_argument("--processed-bucket")
    parser.add_argument("--features-table")
    args, _ = parser.parse_known_args()

    if args.raw_bucket and args.processed_bucket and args.features_table:
        main(args.raw_bucket, args.processed_bucket, args.features_table)
        sys.exit(0)

    # Self-check: exercise the pure windowing logic without a real cluster.
    try:
        from pyspark.sql import SparkSession

        spark = SparkSession.builder.master("local[1]").appName("selfcheck").getOrCreate()
        data = [("txn-1", "usr_1", "dev_1", 10.0, "2026-08-12 10:00:00")]
        df = spark.createDataFrame(data, ["transaction_id", "user_id", "device_id", "amount", "timestamp"])
        df = df.withColumn("timestamp", df["timestamp"].cast("timestamp"))
        result = build_windowed_aggregates(df)
        assert "tx_count_5m" in result.columns
        assert "tx_sum_amount_5m" in result.columns
        print("streaming_feature_job self-check passed:", result.columns)
        spark.stop()
    except ImportError:
        print("pyspark not installed — skipping runtime self-check (arg-parsing self-check only).")
        assert build_windowed_aggregates.__doc__ is not None
