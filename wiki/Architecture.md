# Architecture

```mermaid
flowchart LR
    PayAPI[Payment API]

    subgraph Ingestion["Ingestion (async)"]
        SQS[(SQS FIFO)]
        IngestLambda[ingest Lambda]
        RawS3[(S3 raw zone, Parquet)]
        SNS{{SNS topic}}
    end

    subgraph FeatureStore["Feature Store"]
        FeatureLambda[feature-updater Lambda]
        DDB[(DynamoDB FraudFeatureStore)]
    end

    subgraph Streaming["Streaming - long-running EMR"]
        SparkStream[Structured Streaming - sliding window, 5s trigger]
        ParquetS3[(S3 parquet)]
    end

    subgraph Scoring["Scoring (sync, less than 100ms SLA)"]
        APIGW[API Gateway - IAM auth]
        ScoringLambda[scoring Lambda - container image, XGBoost]
        ModelS3[(S3 model bucket)]
    end

    subgraph Training["Training - nightly, transient EMR"]
        EventBridge{{EventBridge schedule}}
        TrainLambda[trigger Lambda]
        TrainingJob[Spark: salted joins + SQL staging]
        TrainModel[train_model.py - pandas + native XGBoost]
    end

    PayAPI -->|transaction, FIFO| SQS --> IngestLambda
    IngestLambda --> RawS3
    IngestLambda --> SNS
    SNS --> FeatureLambda --> DDB
    RawS3 --> SparkStream
    SparkStream --> DDB
    SparkStream --> ParquetS3

    PayAPI -->|score request| APIGW --> ScoringLambda
    ScoringLambda --> DDB
    ScoringLambda --> ModelS3
    ScoringLambda -->|decision + fraud_score| PayAPI

    EventBridge --> TrainLambda -->|RunJobFlow| TrainingJob
    ParquetS3 --> TrainingJob
    RawS3 --> TrainingJob
    TrainingJob --> TrainModel --> ModelS3
```

## Latency budget (synchronous path)

| Step | Component | Target | SLA |
|---|---|---|---|
| 1 | API Gateway → Scoring Lambda invocation | 10ms | 25ms |
| 2 | Parallel DynamoDB point reads (user + device) | 8ms | 20ms |
| 3 | Feature assembly & preprocessing | 2ms | 5ms |
| 4 | XGBoost inference | 12ms | 30ms |
| 5 | Decision serialization | 3ms | 10ms |
| | **End-to-end** | **35ms** | **<100ms** |

## The four runtime flows

1. **Ingest** (every transaction): Payment API → FIFO SQS (producer
   supplies `MessageDeduplicationId`/`MessageGroupId`) → `lambdas/ingest/handler.py`
   validates and writes raw Parquet to S3 (`date=/hour=` partitioned) →
   publishes SNS → `lambdas/feature_updater/handler.py` fetches that
   transaction from S3 and upserts a "latest known" item into DynamoDB
   (`PK=ENTITY#USER#{id}`, `SK=AGG_REALTIME_V1`). The ingest handler is
   idempotent (deterministic S3 key from `transaction_id`), so FIFO
   redelivery after a partial failure is safe.

2. **Streaming features** (always-on EMR cluster, task nodes autoscale
   2-20 on spot): `spark/streaming_feature_job.py` runs continuously,
   reading the raw S3 Parquet zone and computing 5-minute *sliding*
   window aggregates per user (1-minute slide, 5-second trigger) with
   watermarking. Writes to the same DynamoDB feature table and to S3 as
   Parquet for training.

3. **Scoring** (synchronous, the actual fraud decision, <100ms SLA):
   Payment API → API Gateway (IAM-authed) → container-image
   `lambdas/scoring/handler.py` does a parallel `BatchGetItem` for
   user+device features, runs native XGBoost inference (model cached in
   `/tmp` across warm invocations), returns
   `{transaction_id, decision, fraud_score}` before the payment is
   approved. A circuit breaker returns `{"decision": "REVIEW"}` on any
   failure instead of a 5xx.

4. **Training** (nightly, off the hot path): EventBridge cron →
   `lambdas/training_trigger/handler.py` calls `RunJobFlow` → a transient
   EMR cluster runs two steps: `spark/training_job.py` (SQL feature
   staging with CTEs, key-salted join against the skewed merchant
   dimension via `spark/salting.py`) then `spark/train_model.py` (pandas
   + native XGBoost training) → writes the new model version to S3.

## Module breakdown

| Module | Owns |
|---|---|
| `bootstrap` | S3 state bucket + DynamoDB lock table — applied once, manually |
| `network` | VPC, private subnets, EMR security group, VPC endpoints (no NAT) |
| `kms` | Shared CMK for every encrypted resource in the stack |
| `ingestion` | SQS + DLQ, ingest Lambda, S3 raw zone, SNS fanout |
| `streaming-emr` | Long-running autoscaling EMR cluster, S3 parquet zone |
| `feature-store` | DynamoDB feature table, feature-updater Lambda |
| `ecr` | ECR repo + lifecycle policy for the scoring Lambda's container image |
| `scoring` | API Gateway HTTP API + container-image (XGBoost) scoring Lambda + S3 model bucket |
| `training-emr` | EventBridge schedule + transient EMR training cluster |
| `monitoring` | CloudWatch alarms, ops SNS topic, AWS Budgets |
| `audit` | CloudTrail — management + S3 data events |
| `platform` | Composes every module above for one environment |

Each of `envs/dev`, `envs/staging`, `envs/prod` instantiates `platform`
once, with environment-specific instance counts, spot pricing,
multi-master, and provisioned-concurrency knobs.
