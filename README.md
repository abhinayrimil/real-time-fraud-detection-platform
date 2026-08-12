# Real-Time Fraud Detection Platform

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)

**Project reference: FINSEC-FRAUD-RT-01.** A Terraform skeleton for a
real-time fraud-detection pipeline on AWS targeting **sub-100ms P99
synchronous scoring latency at 10,000+ peak TPS**: FIFO SQS/Lambda
ingestion, a long-running EMR Structured Streaming job for windowed
feature engineering, a DynamoDB feature store, a synchronous
container-image (XGBoost) scoring Lambda behind API Gateway, and a
nightly EMR batch job (with key-salted joins) that retrains the model.

This is an **infrastructure + stub application code skeleton** — the
Terraform is real and `terraform validate`-clean, and the Lambda/PySpark
files are runnable stubs (with a real pytest suite) with the
request/response and data-flow contracts in place. Business logic (a
real trained model) is left for you to fill in.

## Latency Budget (Synchronous Path)

| Step | Component | Target | SLA |
|---|---|---|---|
| 1 | API Gateway → Scoring Lambda invocation | 10ms | 25ms |
| 2 | Parallel DynamoDB point reads (user + device) | 8ms | 20ms |
| 3 | Feature assembly & preprocessing | 2ms | 5ms |
| 4 | XGBoost inference | 12ms | 30ms |
| 5 | Decision serialization | 3ms | 10ms |
| | **End-to-end** | **35ms** | **<100ms** |

## Architecture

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
        DDB[(DynamoDB\nFraudFeatureStore)]
    end

    subgraph Streaming["Streaming (long-running EMR)"]
        SparkStream[Structured Streaming\nsliding window, 5s trigger]
        ParquetS3[(S3 parquet)]
    end

    subgraph Scoring["Scoring (sync, <100ms SLA)"]
        APIGW[API Gateway\nHTTP API, IAM auth]
        ScoringLambda[scoring Lambda\ncontainer image, XGBoost]
        ModelS3[(S3 model bucket)]
    end

    subgraph Training["Training (nightly, transient EMR)"]
        EventBridge{{EventBridge\nschedule}}
        TrainLambda[trigger Lambda]
        TrainingJob[Spark: salted joins\n+ SQL staging]
        TrainModel[train_model.py\npandas + native XGBoost]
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

## Repo Layout

| Path | Contents |
|---|---|
| `terraform/bootstrap/` | S3 state bucket + DynamoDB lock table — apply once, manually |
| `terraform/modules/network/` | VPC, private subnets, EMR security group, VPC endpoints (no NAT) |
| `terraform/modules/kms/` | Shared CMK for all encryption at rest |
| `terraform/modules/ecr/` | ECR repo + lifecycle policy for the scoring Lambda's container image |
| `terraform/modules/ingestion/` | FIFO SQS + DLQ, ingest Lambda, S3 raw zone (Parquet), SNS fanout |
| `terraform/modules/streaming-emr/` | Long-running autoscaling EMR cluster (task nodes 2-20, spot) + S3 parquet zone |
| `terraform/modules/feature-store/` | DynamoDB `FraudFeatureStore` (PK/SK schema) + feature-updater Lambda |
| `terraform/modules/scoring/` | API Gateway HTTP API + container-image scoring Lambda + S3 model bucket |
| `terraform/modules/training-emr/` | EventBridge schedule + transient EMR training cluster (2 steps: staging, train) |
| `terraform/modules/monitoring/` | CloudWatch alarms (SLA-matrix thresholds), ops SNS topic, AWS Budgets |
| `terraform/modules/audit/` | CloudTrail (management + S3 data events) |
| `terraform/modules/platform/` | Composes every module above for one environment |
| `terraform/envs/{dev,staging,prod}/` | Root configs — instantiate `platform` with env-specific tfvars |
| `lambdas/` | Python handler stubs: `ingest`, `feature_updater`, `scoring`, `training_trigger` |
| `spark/` | PySpark: `streaming_feature_job.py`, `training_job.py`, `salting.py`, `train_model.py` |
| `config/` | `emr_bootstrap.sh` (installs pandas/pyarrow/xgboost on cluster nodes), `spark_defaults.conf` |
| `tests/unit/` | pytest — pure-function tests for every Lambda/Spark module |
| `tests/performance/` | `locustfile.py` — 10k TPS load test for the scoring endpoint (SigV4-signed) |

## Deployment Guide

**Prerequisites:** an AWS account, credentials configured (`aws configure`
or SSO profile), [Terraform](https://developer.hashicorp.com/terraform)
>= 1.5, and Docker (for the scoring image).

**1. Bootstrap the state backend (once, manually):**

```bash
cd terraform/bootstrap
terraform init
terraform apply -var="account_suffix=<your-account-id>"
```

**2. Build and push the scoring Lambda's container image** (not run by
Terraform — the `ecr` module only owns the repository):

```bash
cd lambdas/scoring
aws ecr get-login-password --region <region> | docker login --username AWS --password-stdin <account-id>.dkr.ecr.<region>.amazonaws.com
docker build -t <account-id>.dkr.ecr.<region>.amazonaws.com/fraud-detection-<env>-scoring:latest .
docker push <account-id>.dkr.ecr.<region>.amazonaws.com/fraud-detection-<env>-scoring:latest
```

**3. Point an environment at the state backend:**

```bash
cd terraform/envs/dev
cp backend.hcl.example backend.hcl   # fill in bucket/table names from step 1's outputs
terraform init -backend-config=backend.hcl
```

**4. Review and apply:**

```bash
terraform plan
terraform apply
```

Repeat steps 3–4 for `staging` and `prod`, each with its own
`backend.hcl` (different `key`) and `terraform.tfvars` (see each env's
`variables.tf` for the full list of knobs — instance counts, spot
pricing, multi-master, provisioned concurrency, `scoring_image_tag`,
`feature_store_billing_mode`, alert email, budget).

**Required per-env tfvars worth setting explicitly:** `alert_email` (empty
by default — no one gets paged until you set this).

**Running the tests:**

```bash
pip install -r lambdas/scoring/requirements.txt pytest pandas pyarrow
pytest tests/unit/                      # pure-function tests, no AWS needed
locust -f tests/performance/locustfile.py --master   # needs a deployed API + AWS creds
```

## Hardening Notes

A full security/efficiency/HA/cost pass was done during design (see
`wiki/Hardening.md` / the [wiki](../../wiki)). Highlights already built
into this skeleton:

- **Security:** KMS everywhere (S3, DynamoDB, SQS, SNS, ECR), TLS-only
  bucket policies, no NAT gateway (VPC endpoints instead), scoped EMR IAM
  roles (not the broad AWS-managed defaults), IAM-authed + throttled
  scoring API, CloudTrail on management + S3 data events, DynamoDB PITR,
  FIFO SQS with per-message-group dedup (producer-supplied
  `MessageDeduplicationId`).
- **High availability:** optional EMR multi-master for the streaming
  cluster (`enable_multi_master`, on by default in prod), idempotent
  ingest Lambda (safe under FIFO SQS redelivery), scoring Lambda's
  circuit breaker (any failure degrades to `REVIEW`, never a 5xx to the
  payment API).
- **Cost:** on-demand DynamoDB by default (`PROVISIONED` + autoscaling
  available via `feature_store_billing_mode`), S3 lifecycle tiering,
  scheduled scoring provisioned-concurrency (prod only), spot EMR task
  nodes, explicit CloudWatch log retention, AWS Budgets wired to the ops
  SNS topic.
- **SLA monitoring:** CloudWatch alarms tuned to FINSEC-FRAUD-RT-01's
  matrix — scoring Lambda P99 >120ms, Spark `processingDelay` >3000ms,
  DynamoDB `ThrottledRequests` >5/min, SQS message age >15s.
- **Known gaps:** dev/staging EMR clusters are long-running like prod's
  (scheduled start/stop not yet implemented); the spec's automated
  remediation actions (auto-scale EMR on alarm, flip DynamoDB
  autoscaling target on throttling) are alarm-only in this pass, not
  closed-loop; the scoring container image isn't built/pushed and the
  Locust test isn't run against a real endpoint — all three need a
  deployed environment this repo doesn't stand up on its own
  (author-only Terraform, no `terraform apply` run here).

## Contributing

PRs welcome — this is a reference skeleton, no formal process required.
MIT licensed (see [LICENSE](LICENSE)).
