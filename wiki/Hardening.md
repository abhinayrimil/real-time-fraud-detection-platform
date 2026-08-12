# Hardening

A security/efficiency/HA/cost pass was done during design. What's already
built into the skeleton:

## Security

- KMS everywhere — one shared CMK encrypts every S3 bucket, SQS queue, SNS
  topic, and DynamoDB table.
- TLS-only bucket policies (deny any request where `aws:SecureTransport`
  is `false`) on every bucket.
- No NAT gateway — EMR reaches AWS APIs via VPC endpoints (S3, DynamoDB,
  KMS, CloudWatch Logs, EMR) instead, keeping traffic off the public
  internet.
- EMR EC2 instance roles are hand-scoped to exactly the buckets/table each
  cluster touches — not the broad AWS-managed
  `AmazonElasticMapReduceforEC2Role`.
- Scoring API Gateway is IAM-authed (`AWS_IAM` authorizer) and throttled.
- CloudTrail on management events plus S3 data events for the raw and
  model buckets.
- DynamoDB point-in-time recovery enabled on the feature table.
- FIFO SQS uses producer-supplied `MessageDeduplicationId` (not
  content-based dedup) and `MessageGroupId=user_id`, so throughput scales
  across many groups instead of one queue's serial ordering — see
  [[Architecture]].
- ECR repository image tags are immutable, with scan-on-push and a
  KMS-encrypted repository.

## High availability

- Optional EMR multi-master (3 master nodes instead of 1) removes the
  streaming cluster's single point of failure — on by default in prod,
  off in dev/staging (`enable_multi_master`).
- Ingest Lambda is idempotent: the S3 key is deterministic from
  `transaction_id`, so SQS redelivery after a partial failure (S3 written,
  Lambda died before the SNS publish) safely overwrites rather than
  duplicating.
- DynamoDB and SQS are already inherently multi-AZ within the region — no
  extra configuration needed.

## SLA monitoring

CloudWatch alarms tuned to FINSEC-FRAUD-RT-01's SLA matrix (all fire at
the critical threshold — single-tier, same ops SNS topic either way):

| Metric | Critical threshold | Notes |
|---|---|---|
| Scoring Lambda P99 duration | >120ms | Separate alarm from the generic Lambda duration alarm — scoring is the only function on the sub-100ms critical path |
| Spark `processingDelay` | >3000ms | Log metric filter on the streaming EMR driver logs |
| DynamoDB `ThrottledRequests` | >5/min | New in this pass — throttled feature reads threaten the scoring SLA without ever showing up as a Lambda error |
| SQS `ApproximateAgeOfOldestMessage` | >15s | Retuned down from a flat 60s threshold |

The spec's automated remediation actions (auto-scale EMR task nodes on
processing delay, flip DynamoDB autoscaling target on throttling, trigger
provisioned concurrency on P99 breach) are alarm-only in this pass, not
wired to actually call the scaling APIs — a documented follow-up, not a
silent gap.

## Cost

- DynamoDB on-demand billing — matches spiky, transaction-driven load
  without guessing capacity.
- Spot task nodes on both EMR clusters (core nodes stay on-demand — they
  hold state and need stability).
- S3 lifecycle tiering to Infrequent Access / Glacier on raw and processed
  data instead of leaving everything on Standard indefinitely.
- Scoring Lambda provisioned concurrency is scheduled (peak hours only) in
  prod, not flat 24/7 — off entirely in dev/staging.
- Explicit CloudWatch Logs retention on every log group (default is
  unbounded).
- AWS Budgets wired to the ops SNS topic, alerting at 80% of a
  per-environment monthly forecast.

## Deliberate simplifications (with an upgrade path)

- **EMR in-transit encryption** is off — enabling it needs a PEM
  certificate bundle uploaded to S3 (ACM Private CA or a self-managed CA),
  out of scope for a Terraform-only skeleton. At-rest encryption (S3
  SSE-KMS, local disk) is on.
- **Streaming batch-duration alarm** assumes Spark's structured-streaming
  progress logs contain a `"durationMs"` field in the driver log stream —
  confirm against the actual EMR release's log4j format before relying on
  it in production.
- **Dev/staging EMR scheduling** — see [[Deployment]]'s known gap.
