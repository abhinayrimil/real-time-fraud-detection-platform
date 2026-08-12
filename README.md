# Real-Time Fraud Detection Platform

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

A Terraform skeleton for a sub-second, real-time fraud-detection pipeline on
AWS: SQS/Lambda ingestion, a long-running EMR Structured Streaming job for
windowed feature engineering, a DynamoDB feature store, a synchronous
scoring API, and a nightly EMR batch job that retrains the model.

This is an **infrastructure + stub application code skeleton** — the
Terraform is real and `terraform validate`-clean, and the Lambda/PySpark
files are runnable stubs with the request/response and data-flow contracts
in place. Business logic (real fraud features, a real trained model) is
left for you to fill in.

## Architecture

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
        DDB[(DynamoDB\nfeature store)]
    end

    subgraph Streaming["Streaming (long-running EMR)"]
        SparkStream[Structured Streaming job]
        ParquetS3[(S3 parquet)]
    end

    subgraph Scoring
        APIGW[API Gateway\nHTTP API, IAM auth]
        ScoringLambda[scoring Lambda]
        ModelS3[(S3 model bucket)]
    end

    subgraph Training["Training (nightly, transient EMR)"]
        EventBridge{{EventBridge\nschedule}}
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

## Repo Layout

| Path | Contents |
|---|---|
| `terraform/bootstrap/` | S3 state bucket + DynamoDB lock table — apply once, manually |
| `terraform/modules/network/` | VPC, private subnets, EMR security group, VPC endpoints (no NAT) |
| `terraform/modules/kms/` | Shared CMK for all encryption at rest |
| `terraform/modules/ingestion/` | SQS + DLQ, ingest Lambda, S3 raw zone, SNS fanout |
| `terraform/modules/streaming-emr/` | Long-running autoscaling EMR cluster + S3 parquet zone |
| `terraform/modules/feature-store/` | DynamoDB feature table + feature-updater Lambda |
| `terraform/modules/scoring/` | API Gateway HTTP API + scoring Lambda + S3 model bucket |
| `terraform/modules/training-emr/` | EventBridge schedule + transient EMR training cluster |
| `terraform/modules/monitoring/` | CloudWatch alarms, ops SNS topic, AWS Budgets |
| `terraform/modules/audit/` | CloudTrail (management + S3 data events) |
| `terraform/modules/platform/` | Composes every module above for one environment |
| `terraform/envs/{dev,staging,prod}/` | Root configs — instantiate `platform` with env-specific tfvars |
| `lambdas/` | Python handler stubs: `ingest`, `feature_updater`, `scoring`, `training_trigger` |
| `spark/` | PySpark job stubs: `streaming_feature_job.py`, `training_job.py` |

## Deployment Guide

**Prerequisites:** an AWS account, credentials configured (`aws configure`
or SSO profile), and [Terraform](https://developer.hashicorp.com/terraform)
>= 1.5.

**1. Bootstrap the state backend (once, manually):**

```bash
cd terraform/bootstrap
terraform init
terraform apply -var="account_suffix=<your-account-id>"
```

**2. Point an environment at that backend:**

```bash
cd terraform/envs/dev
cp backend.hcl.example backend.hcl   # fill in bucket/table names from step 1's outputs
terraform init -backend-config=backend.hcl
```

**3. Review and apply:**

```bash
terraform plan
terraform apply
```

Repeat step 2–3 for `staging` and `prod`, each with its own `backend.hcl`
(different `key`) and `terraform.tfvars` (see each env's `variables.tf` for
the full list of knobs — instance counts, spot pricing, multi-master,
provisioned concurrency, alert email, budget).

**Required per-env tfvars worth setting explicitly:** `alert_email` (empty
by default — no one gets paged until you set this).

## Hardening Notes

A full security/efficiency/HA/cost pass was done during design (see the
project's planning doc). Highlights already built into this skeleton:

- **Security:** KMS everywhere (S3, DynamoDB, SQS, SNS), TLS-only bucket
  policies, no NAT gateway (VPC endpoints instead), scoped EMR IAM roles
  (not the broad AWS-managed defaults), IAM-authed + throttled scoring API,
  CloudTrail on management + S3 data events, DynamoDB PITR.
- **High availability:** optional EMR multi-master for the streaming
  cluster (`enable_multi_master`, on by default in prod), idempotent ingest
  Lambda (safe under SQS redelivery).
- **Cost:** on-demand DynamoDB, S3 lifecycle tiering, scheduled scoring
  provisioned-concurrency (prod only), spot task nodes, explicit CloudWatch
  log retention, AWS Budgets wired to the ops SNS topic.
- **Known gap:** dev/staging EMR clusters are long-running like prod's —
  scheduled start/stop to cut non-prod idle cost is a documented follow-up,
  not yet implemented (needs a start/stop Lambda + EventBridge schedule).

## Contributing

PRs welcome — this is a reference skeleton, no formal process required.
MIT licensed (see [LICENSE](LICENSE)).
