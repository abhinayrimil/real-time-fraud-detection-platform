# Real-Time Fraud Detection Platform

**Project reference: FINSEC-FRAUD-RT-01.** A Terraform skeleton for a
real-time fraud-detection pipeline on AWS targeting **sub-100ms P99
synchronous scoring latency at 10,000+ peak TPS**: FIFO SQS/Lambda
ingestion, a long-running EMR Structured Streaming job for windowed
feature engineering, a DynamoDB feature store, a synchronous
container-image (XGBoost) scoring Lambda behind API Gateway, and a
nightly EMR batch job (with key-salted joins) that retrains the model.

This is an **infrastructure + stub application code skeleton** — the
Terraform is real and `terraform validate`-clean across all three
environments, and the Lambda/PySpark files are runnable stubs (backed by
a real pytest suite) with the request/response and data-flow contracts
in place. Business logic (a real trained model) is left for you to fill
in.

**Nothing is deployed by default.** `terraform apply` has not been run
against a real AWS account as part of building this repo.

## Pages

- [[Architecture]] — the four runtime flows, module breakdown, diagram, latency budget
- [[Deployment]] — how to actually stand this up on AWS, including the container image build
- [[Hardening]] — the security / HA / cost decisions and the SLA alarm matrix

## Links

- [Source on GitHub](https://github.com/abhinayrimil/real-time-fraud-detection-platform)
- [Live overview page](https://abhinayrimil.github.io/real-time-fraud-detection-platform/)
- [Build blog](https://abhinayrimil.github.io/real-time-fraud-detection-platform/blog.html)
- [README](https://github.com/abhinayrimil/real-time-fraud-detection-platform/blob/master/README.md)
- [MIT License](https://github.com/abhinayrimil/real-time-fraud-detection-platform/blob/master/LICENSE)
