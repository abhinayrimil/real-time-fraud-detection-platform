"""Load test for the scoring endpoint at FINSEC-FRAUD-RT-01's 10,000+ peak
TPS milestone. POSTs realistic transaction payloads to POST /score.

The scoring API Gateway route is AWS_IAM-authed (a deliberate hardening
choice — see wiki/Hardening), so every request needs SigV4 signing, not
just a bearer token. sign_request() below signs with whatever credentials
are in the environment (an IAM role/profile with execute-api:Invoke on
this API), the same way any other AWS SDK call would authenticate.

Run distributed, per the spec's "Locust distributed workers" note:
    locust -f tests/performance/locustfile.py --master
    locust -f tests/performance/locustfile.py --worker --master-host=<master-ip>

Can't be run against a real endpoint in this repo/session — nothing's
deployed (author-only Terraform, see README). Point SCORING_API_HOST at a
real deployed API Gateway custom domain or invoke URL host when ready.
"""

import json
import os
import random
import uuid

from locust import HttpUser, between, task

AWS_REGION = os.environ.get("AWS_REGION", "us-east-1")
SCORING_API_HOST = os.environ.get("SCORING_API_HOST", "example.execute-api.us-east-1.amazonaws.com")


def sign_request(method: str, url: str, body: str, region: str):
    """SigV4-sign a request for API Gateway's AWS_IAM authorizer, using
    whatever credentials are available in the environment (env vars,
    shared config, instance/task role — same resolution order as any
    other boto3 call)."""
    import boto3
    from botocore.auth import SigV4Auth
    from botocore.awsrequest import AWSRequest

    request = AWSRequest(method=method, url=url, data=body, headers={"Content-Type": "application/json"})
    credentials = boto3.Session().get_credentials()
    SigV4Auth(credentials, "execute-api", region).add_auth(request)
    return dict(request.headers)


def fake_transaction() -> dict:
    return {
        "transaction_id": str(uuid.uuid4()),
        "user_id": f"usr_{random.randint(1, 100000)}",
        "device_id": f"dev_{random.randint(1, 20000)}",
        "amount": round(random.uniform(1.0, 5000.0), 2),
    }


class ScoringUser(HttpUser):
    host = f"https://{SCORING_API_HOST}"
    # No think time by default — the point is sustained peak throughput,
    # not simulating human pacing between requests.
    wait_time = between(0, 0)

    @task
    def score_transaction(self):
        body = json.dumps(fake_transaction())
        url = f"{self.host}/score"
        headers = sign_request("POST", url, body, AWS_REGION)
        self.client.post("/score", data=body, headers=headers, name="/score")


if __name__ == "__main__":
    # Self-check: exercise the pure payload-building logic without hitting
    # a real endpoint or needing AWS credentials.
    txn = fake_transaction()
    assert set(txn.keys()) == {"transaction_id", "user_id", "device_id", "amount"}
    assert 1.0 <= txn["amount"] <= 5000.0

    txn2 = fake_transaction()
    assert txn["transaction_id"] != txn2["transaction_id"], "transaction ids must be unique per request"

    print("locustfile self-check passed:", txn)
