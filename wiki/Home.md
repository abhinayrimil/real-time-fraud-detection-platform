# Real-Time Fraud Detection Platform

A Terraform skeleton for a sub-second, real-time fraud-detection pipeline
on AWS: SQS/Lambda ingestion, a long-running EMR Structured Streaming job
for windowed feature engineering, a DynamoDB feature store, a synchronous
scoring API, and a nightly EMR batch job that retrains the model.

This is an **infrastructure + stub application code skeleton** — the
Terraform is real and `terraform validate`-clean across all three
environments, and the Lambda/PySpark files are runnable stubs with the
request/response and data-flow contracts in place. Business logic (real
fraud features, a real trained model) is left for you to fill in.

**Nothing is deployed by default.** `terraform apply` has not been run
against a real AWS account as part of building this repo.

## Pages

- [[Architecture]] — the four runtime flows, module breakdown, diagram
- [[Deployment]] — how to actually stand this up on AWS
- [[Hardening]] — the security / HA / cost decisions and why

## Links

- [Source on GitHub](https://github.com/abhinayrimil/real-time-fraud-detection-platform)
- [Live overview page](https://abhinayrimil.github.io/real-time-fraud-detection-platform/)
- [README](https://github.com/abhinayrimil/real-time-fraud-detection-platform/blob/master/README.md)
- [MIT License](https://github.com/abhinayrimil/real-time-fraud-detection-platform/blob/master/LICENSE)
