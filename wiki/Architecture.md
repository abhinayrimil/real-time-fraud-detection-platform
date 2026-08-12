# Architecture

```mermaid
flowchart LR
    PayAPI[Payment API]

    subgraph Ingestion
        SQS[(SQS)]
        IngestLambda[ingest Lambda]
        RawS3[(S3 raw zone)]
        SNS{{SNS topic}}
    end

    subgraph FeatureStore["Feature Store"]
        FeatureLambda[feature-updater Lambda]
        DDB[(DynamoDB feature store)]
    end

    subgraph Streaming["Streaming - long-running EMR"]
        SparkStream[Structured Streaming job]
        ParquetS3[(S3 parquet)]
    end

    subgraph Scoring
        APIGW[API Gateway - IAM auth]
        ScoringLambda[scoring Lambda]
        ModelS3[(S3 model bucket)]
    end

    subgraph Training["Training - nightly, transient EMR"]
        EventBridge{{EventBridge schedule}}
        TrainLambda[trigger Lambda]
        TrainingJob[Spark MLlib training job]
    end

    PayAPI -->|transaction| SQS --> IngestLambda
    IngestLambda --> RawS3
    IngestLambda --> SNS
    SNS --> FeatureLambda --> DDB
    RawS3 --> SparkStream
    SparkStream --> DDB
    SparkStream --> ParquetS3

    PayAPI -->|score request| APIGW --> ScoringLambda
    ScoringLambda --> DDB
    ScoringLambda --> ModelS3
    ScoringLambda -->|fraud probability| PayAPI

    EventBridge --> TrainLambda -->|RunJobFlow| TrainingJob
    ParquetS3 --> TrainingJob
    RawS3 --> TrainingJob
    TrainingJob --> ModelS3
```

## The four runtime flows

1. **Ingest** (every transaction): Payment API → SQS → `lambdas/ingest/handler.py`
   validates and writes raw JSON to S3 (`date=/hour=` partitioned) →
   publishes SNS → `lambdas/feature_updater/handler.py` fetches that
   transaction from S3 and upserts a "latest known" item into DynamoDB.
   The ingest handler is idempotent (deterministic S3 key from
   `transaction_id`), so SQS redelivery after a partial failure is safe.

2. **Streaming features** (always-on EMR cluster): `spark/streaming_feature_job.py`
   runs continuously, reading the raw S3 stream and computing 5-minute
   windowed aggregates per device (transaction count, average amount) with
   watermarking. Writes to the same DynamoDB feature table (richer than the
   Lambda's "latest" fallback) and to S3 as Parquet for training.

3. **Scoring** (synchronous, the actual fraud decision): Payment API → API
   Gateway (IAM-authed) → `lambdas/scoring/handler.py` reads the entity's
   features from DynamoDB, loads the MLeap model bundle from S3 (cached in
   `/tmp` across warm invocations), scores it, returns
   `{fraud_probability, decision}` before the payment is approved.

4. **Training** (nightly, off the hot path): EventBridge cron →
   `lambdas/training_trigger/handler.py` calls `RunJobFlow` → a transient
   EMR cluster runs `spark/training_job.py` (SQL feature staging with CTEs,
   MLlib training, MLeap export) → writes the new model version to S3.

## Module breakdown

| Module | Owns |
|---|---|
| `bootstrap` | S3 state bucket + DynamoDB lock table — applied once, manually |
| `network` | VPC, private subnets, EMR security group, VPC endpoints (no NAT) |
| `kms` | Shared CMK for every encrypted resource in the stack |
| `ingestion` | SQS + DLQ, ingest Lambda, S3 raw zone, SNS fanout |
| `streaming-emr` | Long-running autoscaling EMR cluster, S3 parquet zone |
| `feature-store` | DynamoDB feature table, feature-updater Lambda |
| `scoring` | API Gateway HTTP API + scoring Lambda + S3 model bucket |
| `training-emr` | EventBridge schedule + transient EMR training cluster |
| `monitoring` | CloudWatch alarms, ops SNS topic, AWS Budgets |
| `audit` | CloudTrail — management + S3 data events |
| `platform` | Composes every module above for one environment |

Each of `envs/dev`, `envs/staging`, `envs/prod` instantiates `platform`
once, with environment-specific instance counts, spot pricing,
multi-master, and provisioned-concurrency knobs.
