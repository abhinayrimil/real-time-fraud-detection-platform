# Deployment

**Prerequisites:** an AWS account, credentials configured (`aws configure`
or an SSO profile), and [Terraform](https://developer.hashicorp.com/terraform)
>= 1.5.

## 1. Bootstrap the state backend (once, manually)

```bash
cd terraform/bootstrap
terraform init
terraform apply -var="account_suffix=<your-account-id>"
```

## 2. Point an environment at that backend

```bash
cd terraform/envs/dev
cp backend.hcl.example backend.hcl   # fill in bucket/table names from step 1's outputs
terraform init -backend-config=backend.hcl
```

## 3. Review and apply

```bash
terraform plan
terraform apply
```

Repeat steps 2–3 for `staging` and `prod`, each with its own
`backend.hcl` (different `key`) and `terraform.tfvars` — see each env's
`variables.tf` for the full list of knobs (instance counts, spot pricing,
multi-master, provisioned concurrency, alert email, budget).

## Worth setting explicitly

`alert_email` is empty by default in every env — no one gets paged on the
ops SNS topic until you set it in `terraform.tfvars`.

## Known gap

Dev/staging EMR streaming clusters are long-running like prod's — scheduled
start/stop to cut non-prod idle cost is a documented follow-up, not yet
implemented (needs a start/stop Lambda + EventBridge schedule).
