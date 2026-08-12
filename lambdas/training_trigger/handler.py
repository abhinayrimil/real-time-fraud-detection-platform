"""EventBridge (nightly) -> RunJobFlow: launches a transient EMR cluster
that runs the nightly feature-staging job (training_job.py, with
salting.py on --py-files for the skewed merchant join) followed by
train_model.py (native XGBoost training), then terminates itself
(KeepJobFlowAliveWhenNoSteps=False).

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
        "BootstrapActions": [
            {
                "Name": "install-python-deps",
                "ScriptBootstrapAction": {"Path": os.environ["BOOTSTRAP_S3_PATH"]},
            }
        ],
        "Configurations": [
            {
                "Classification": "spark-defaults",
                "Properties": {
                    "spark.sql.shuffle.partitions": "200",
                    "spark.sql.adaptive.enabled": "true",
                    "spark.sql.adaptive.skewJoin.enabled": "true",
                    "spark.executor.extraJavaOptions": "-XX:+UseG1GC -XX:InitiatingHeapOccupancyPercent=35",
                },
            }
        ],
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
                "Name": "nightly-feature-staging",
                "ActionOnFailure": "TERMINATE_CLUSTER",
                "HadoopJarStep": {
                    "Jar": "command-runner.jar",
                    "Args": [
                        "spark-submit",
                        "--deploy-mode", "cluster",
                        "--py-files", os.environ["SALTING_SCRIPT_S3_PATH"],
                        os.environ["SCRIPT_S3_PATH"],
                        "--raw-bucket", os.environ["RAW_BUCKET"],
                        "--processed-bucket", os.environ["PROCESSED_BUCKET"],
                        "--model-bucket", os.environ["MODEL_BUCKET"],
                    ],
                },
            },
            {
                "Name": "train-model",
                "ActionOnFailure": "TERMINATE_CLUSTER",
                "HadoopJarStep": {
                    "Jar": "command-runner.jar",
                    "Args": [
                        "spark-submit",
                        "--deploy-mode", "cluster",
                        os.environ["TRAIN_MODEL_S3_PATH"],
                        "--processed-bucket", os.environ["PROCESSED_BUCKET"],
                        "--model-bucket", os.environ["MODEL_BUCKET"],
                    ],
                },
            },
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
            "RELEASE_LABEL": "emr-6.15.0",
            "LOG_URI": "s3://raw-bucket/emr-logs/training/",
            "SUBNET_ID": "subnet-fake",
            "SECURITY_GROUP_ID": "sg-fake",
            "SERVICE_ROLE_ARN": "arn:aws:iam::123456789012:role/fake-service",
            "INSTANCE_PROFILE_ARN": "arn:aws:iam::123456789012:instance-profile/fake-ec2",
            "SECURITY_CONFIGURATION": "fake-sec-config",
            "MASTER_INSTANCE_TYPE": "r5.xlarge",
            "CORE_INSTANCE_TYPE": "r5.2xlarge",
            "CORE_INSTANCE_COUNT": "2",
            "TASK_INSTANCE_TYPE": "r5.2xlarge",
            "TASK_INSTANCE_COUNT": "2",
            "TASK_SPOT_BID_PRICE": "0.20",
            "SCRIPT_S3_PATH": "s3://raw-bucket/scripts/training_job.py",
            "SALTING_SCRIPT_S3_PATH": "s3://raw-bucket/scripts/salting.py",
            "TRAIN_MODEL_S3_PATH": "s3://raw-bucket/scripts/train_model.py",
            "BOOTSTRAP_S3_PATH": "s3://raw-bucket/scripts/emr_bootstrap.sh",
            "RAW_BUCKET": "raw-bucket",
            "PROCESSED_BUCKET": "processed-bucket",
            "MODEL_BUCKET": "model-bucket",
        }
    )
    args = build_run_job_flow_args()
    assert args["Instances"]["InstanceGroups"][2]["Market"] == "SPOT"
    assert args["Instances"]["KeepJobFlowAliveWhenNoSteps"] is False
    assert len(args["Steps"]) == 2, "expected staging + train_model steps"
    assert "--py-files" in args["Steps"][0]["HadoopJarStep"]["Args"]
    assert args["Steps"][1]["HadoopJarStep"]["Args"][3] == "s3://raw-bucket/scripts/train_model.py"
    assert args["BootstrapActions"][0]["ScriptBootstrapAction"]["Path"] == "s3://raw-bucket/scripts/emr_bootstrap.sh"
    print("training_trigger handler self-check passed:", len(args["Steps"]), "steps")
