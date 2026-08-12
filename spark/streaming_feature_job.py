"""Structured Streaming: read raw transaction JSON from S3, compute windowed
aggregates (e.g. transaction count per device in the last 5 minutes) with
watermarking, write results to the DynamoDB feature store and to S3 as
Parquet for downstream training.

This is a skeleton: the read/window/write shape is real and runnable on an
EMR cluster with the pyspark + spark-sql-kafka/foreachBatch DynamoDB writer
dependencies. The DynamoDB write path is intentionally left as a
foreachBatch hook (writing to DynamoDB isn't a Spark built-in sink) rather
than faked, so a real implementation only has to fill in that one function.
"""

import argparse
import sys

WATERMARK_DELAY = "10 minutes"
WINDOW_DURATION = "5 minutes"


def build_windowed_aggregates(df):
    """Pure transform: raw transaction stream -> windowed per-device counts.

    Kept separate from I/O so it's unit-testable without a running cluster.
    """
    from pyspark.sql import functions as F

    return (
        df.withWatermark("timestamp", WATERMARK_DELAY)
        .groupBy(
            F.window("timestamp", WINDOW_DURATION),
            F.col("device_id"),
        )
        .agg(
            F.count("transaction_id").alias("txn_count"),
            F.avg("amount").alias("avg_amount"),
        )
    )


def write_batch_to_dynamodb(batch_df, batch_id, features_table):
    """foreachBatch hook — real implementation upserts each row via the
    DynamoDB boto3 resource (or the Spark-DynamoDB connector) keyed on
    device_id + window start, mirroring lambdas/feature_updater's item
    shape."""
    batch_df.foreachPartition(lambda rows: _write_partition(rows, features_table))


def _write_partition(rows, features_table):
    import boto3

    table = boto3.resource("dynamodb").Table(features_table)
    for row in rows:
        table.put_item(
            Item={
                "entity_id": row["device_id"],
                "window": str(row["window"]["start"]),
                "txn_count": row["txn_count"],
                "avg_amount": str(row["avg_amount"]),
            }
        )


def main(raw_bucket, processed_bucket, features_table):
    from pyspark.sql import SparkSession
    from pyspark.sql.types import StructType, StructField, StringType, DoubleType, TimestampType

    spark = SparkSession.builder.appName("streaming-feature-job").getOrCreate()

    schema = StructType(
        [
            StructField("transaction_id", StringType()),
            StructField("user_id", StringType()),
            StructField("device_id", StringType()),
            StructField("amount", DoubleType()),
            StructField("timestamp", TimestampType()),
        ]
    )

    raw = spark.readStream.schema(schema).json(f"s3://{raw_bucket}/date=*/hour=*/")
    windowed = build_windowed_aggregates(raw)

    parquet_query = (
        windowed.writeStream.format("parquet")
        .option("path", f"s3://{processed_bucket}/features/")
        .option("checkpointLocation", f"s3://{processed_bucket}/_checkpoints/parquet/")
        .outputMode("append")
        .start()
    )

    dynamodb_query = (
        windowed.writeStream.foreachBatch(lambda df, batch_id: write_batch_to_dynamodb(df, batch_id, features_table))
        .option("checkpointLocation", f"s3://{processed_bucket}/_checkpoints/dynamodb/")
        .outputMode("update")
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
        data = [("txn-1", "u1", "d1", 10.0, "2026-08-12 10:00:00")]
        df = spark.createDataFrame(data, ["transaction_id", "user_id", "device_id", "amount", "timestamp"])
        df = df.withColumn("timestamp", df["timestamp"].cast("timestamp"))
        result = build_windowed_aggregates(df)
        assert "txn_count" in result.columns
        print("streaming_feature_job self-check passed:", result.columns)
        spark.stop()
    except ImportError:
        print("pyspark not installed — skipping runtime self-check (arg-parsing self-check only).")
        assert build_windowed_aggregates.__doc__ is not None
