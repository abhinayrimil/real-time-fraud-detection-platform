# Deployment

**Prerequisites:** an AWS account, credentials configured (`aws configure`
or an SSO profile), [Terraform](https://developer.hashicorp.com/terraform)
>= 1.5, and Docker (for the scoring image).

## 1. Bootstrap the state backend (once, manually)

```bash
cd terraform/bootstrap
terraform init
terraform apply -var="account_suffix=<your-account-id>"
```

## 2. Build and push the scoring Lambda's container image

Not run by Terraform — the `ecr` module only owns the repository, not the
image contents:

```bash
cd lambdas/scoring
aws ecr get-login-password --region <region> | docker login --username AWS --password-stdin <account-id>.dkr.ecr.<region>.amazonaws.com
docker build -t <account-id>.dkr.ecr.<region>.amazonaws.com/fraud-detection-<env>-scoring:latest .
docker push <account-id>.dkr.ecr.<region>.amazonaws.com/fraud-detection-<env>-scoring:latest
```

## 3. Point an environment at the state backend

```bash
cd terraform/envs/dev
cp backend.hcl.example backend.hcl   # fill in bucket/table names from step 1's outputs
terraform init -backend-config=backend.hcl
```

## 4. Review and apply

```bash
terraform plan
terraform apply
```

Repeat steps 3–4 for `staging` and `prod`, each with its own
`backend.hcl` (different `key`) and `terraform.tfvars` — see each env's
`variables.tf` for the full list of knobs (instance counts, spot pricing,
multi-master, provisioned concurrency, `scoring_image_tag`,
`feature_store_billing_mode`, alert email, budget).

## Running the tests

```bash
pip install -r lambdas/scoring/requirements.txt pytest pandas pyarrow
pytest tests/unit/                                    # no AWS needed
locust -f tests/performance/locustfile.py --master     # needs a deployed API + AWS creds
```

## Worth setting explicitly

`alert_email` is empty by default in every env — no one gets paged on the
ops SNS topic until you set it in `terraform.tfvars`.

## Known gap

Dev/staging EMR streaming clusters are long-running like prod's — scheduled
start/stop to cut non-prod idle cost is a documented follow-up, not yet
implemented (needs a start/stop Lambda + EventBridge schedule).
