"""EventBridge (nightly) -> RunJobFlow: launches a transient EMR cluster
that runs spark/training_job.py and terminates itself when the step
finishes (KeepJobFlowAliveWhenNoSteps=False).

All cluster parameters come from environment variables set by the
training-emr Terraform module, so this Lambda has no hardcoded
infrastructure details — it's a thin RunJobFlow request builder.

boto3 client is created lazily so this module (and its self-check) can be
imported/run without boto3 installed.
"""

import os

_clients = {}


def get_emr_client():
    if "emr" not in _clients:
        import boto3

        _clients["emr"] = boto3.client("emr")
    return _clients["emr"]


def build_run_job_flow_args() -> dict:
    instance_groups = [
        {
            "Name": "master",
            "InstanceRole": "MASTER",
            "InstanceType": os.environ["MASTER_INSTANCE_TYPE"],
            "InstanceCount": 1,
        },
        {
            "Name": "core",
            "InstanceRole": "CORE",
            "InstanceType": os.environ["CORE_INSTANCE_TYPE"],
            "InstanceCount": int(os.environ["CORE_INSTANCE_COUNT"]),
        },
    ]

    task_group = {
        "Name": "task",
        "InstanceRole": "TASK",
        "InstanceType": os.environ["TASK_INSTANCE_TYPE"],
        "InstanceCount": int(os.environ["TASK_INSTANCE_COUNT"]),
        "Market": "ON_DEMAND",
    }
    if os.environ.get("TASK_SPOT_BID_PRICE"):
        task_group["Market"] = "SPOT"
        task_group["BidPrice"] = os.environ["TASK_SPOT_BID_PRICE"]
    instance_groups.append(task_group)

    return {
        "Name": "fraud-detection-training",
        "ReleaseLabel": os.environ["RELEASE_LABEL"],
        "Applications": [{"Name": "Spark"}],
        "LogUri": os.environ["LOG_URI"],
        "ServiceRole": os.environ["SERVICE_ROLE_ARN"],
        "JobFlowRole": os.environ["INSTANCE_PROFILE_ARN"],
        "SecurityConfiguration": os.environ["SECURITY_CONFIGURATION"],
        "Instances": {
            "InstanceGroups": instance_groups,
            "Ec2SubnetId": os.environ["SUBNET_ID"],
            "AdditionalMasterSecurityGroups": [os.environ["SECURITY_GROUP_ID"]],
            "AdditionalSlaveSecurityGroups": [os.environ["SECURITY_GROUP_ID"]],
            "KeepJobFlowAliveWhenNoSteps": False,
            "TerminationProtected": False,
        },
        "Steps": [
            {
                "Name": "training-job",
                "ActionOnFailure": "TERMINATE_CLUSTER",
                "HadoopJarStep": {
                    "Jar": "command-runner.jar",
                    "Args": [
                        "spark-submit",
                        "--deploy-mode", "cluster",
                        os.environ["SCRIPT_S3_PATH"],
                        "--raw-bucket", os.environ["RAW_BUCKET"],
                        "--processed-bucket", os.environ["PROCESSED_BUCKET"],
                        "--model-bucket", os.environ["MODEL_BUCKET"],
                    ],
                },
            }
        ],
    }


def lambda_handler(event, context):
    emr = get_emr_client()
    args = build_run_job_flow_args()
    response = emr.run_job_flow(**args)
    return {"job_flow_id": response["JobFlowId"]}


if __name__ == "__main__":
    os.environ.update(
        {
            "RELEASE_LABEL": "emr-7.1.0",
            "LOG_URI": "s3://raw-bucket/emr-logs/training/",
            "SUBNET_ID": "subnet-fake",
            "SECURITY_GROUP_ID": "sg-fake",
            "SERVICE_ROLE_ARN": "arn:aws:iam::123456789012:role/fake-service",
            "INSTANCE_PROFILE_ARN": "arn:aws:iam::123456789012:instance-profile/fake-ec2",
            "SECURITY_CONFIGURATION": "fake-sec-config",
            "MASTER_INSTANCE_TYPE": "m5.xlarge",
            "CORE_INSTANCE_TYPE": "m5.xlarge",
            "CORE_INSTANCE_COUNT": "2",
            "TASK_INSTANCE_TYPE": "m5.xlarge",
            "TASK_INSTANCE_COUNT": "2",
            "TASK_SPOT_BID_PRICE": "0.10",
            "SCRIPT_S3_PATH": "s3://raw-bucket/scripts/training_job.py",
            "RAW_BUCKET": "raw-bucket",
            "PROCESSED_BUCKET": "processed-bucket",
            "MODEL_BUCKET": "model-bucket",
        }
    )
    args = build_run_job_flow_args()
    assert args["Instances"]["InstanceGroups"][2]["Market"] == "SPOT"
    assert args["Instances"]["KeepJobFlowAliveWhenNoSteps"] is False
    assert args["Steps"][0]["HadoopJarStep"]["Args"][3] == "s3://raw-bucket/scripts/training_job.py"
    print("training_trigger handler self-check passed")
