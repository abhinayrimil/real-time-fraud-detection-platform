import os

from conftest import load_module

training_trigger = load_module("training_trigger_handler", "lambdas/training_trigger/handler.py")

FAKE_ENV = {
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


def _with_fake_env():
    os.environ.update(FAKE_ENV)


def test_task_group_is_spot_when_bid_price_set():
    _with_fake_env()
    args = training_trigger.build_run_job_flow_args()
    assert args["Instances"]["InstanceGroups"][2]["Market"] == "SPOT"


def test_cluster_terminates_after_steps():
    _with_fake_env()
    args = training_trigger.build_run_job_flow_args()
    assert args["Instances"]["KeepJobFlowAliveWhenNoSteps"] is False


def test_two_steps_staging_then_train_model():
    _with_fake_env()
    args = training_trigger.build_run_job_flow_args()
    assert len(args["Steps"]) == 2
    assert args["Steps"][0]["Name"] == "nightly-feature-staging"
    assert args["Steps"][1]["Name"] == "train-model"


def test_salting_shipped_via_py_files_on_staging_step():
    _with_fake_env()
    args = training_trigger.build_run_job_flow_args()
    staging_args = args["Steps"][0]["HadoopJarStep"]["Args"]
    assert "--py-files" in staging_args
    assert FAKE_ENV["SALTING_SCRIPT_S3_PATH"] in staging_args


def test_bootstrap_action_installs_python_deps():
    _with_fake_env()
    args = training_trigger.build_run_job_flow_args()
    assert args["BootstrapActions"][0]["ScriptBootstrapAction"]["Path"] == FAKE_ENV["BOOTSTRAP_S3_PATH"]
