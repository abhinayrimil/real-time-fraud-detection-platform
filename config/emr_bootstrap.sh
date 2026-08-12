#!/bin/bash
# EMR bootstrap action, run on every node at cluster launch.
# Installs the Python deps training_job.py / train_model.py need beyond
# what the EMR Spark AMI ships with (pandas/pyarrow for the pandas-based
# training step, xgboost for native model training — see spark/train_model.py
# for why training is plain XGBoost, not Spark MLlib).
set -euo pipefail

sudo python3 -m pip install --quiet \
  "pandas>=2.0" \
  "pyarrow>=14" \
  "xgboost>=2.0"
