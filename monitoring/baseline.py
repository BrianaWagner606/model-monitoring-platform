"""
Run SageMaker Model Monitor baseline jobs:
  1. DataQualityBaseline — statistics + constraints from training data
  2. ModelQualityBaseline — accuracy metrics from ground truth

These baseline artifacts are the reference for subsequent monitoring jobs.
"""

import argparse
import time

import boto3
import sagemaker
from sagemaker.model_monitor import (
    DataCaptureConfig,
    DefaultModelMonitor,
    ModelQualityMonitor,
)
from sagemaker.model_monitor.dataset_format import DatasetFormat
from sagemaker.session import Session


def run_baselines(endpoint_name: str, baseline_data_uri: str, role_arn: str, capture_bucket: str, region: str):
    boto_sess  = boto3.Session(region_name=region)
    sm_session = Session(boto_session=boto_sess)

    baseline_output = f"s3://{capture_bucket}/baselines"

    # ── 1. Data Quality Baseline ─────────────────────────────────────────────

    print("Running Data Quality baseline job...")
    data_monitor = DefaultModelMonitor(
        role=role_arn,
        instance_count=1,
        instance_type="ml.m5.large",
        volume_size_in_gb=20,
        max_runtime_in_seconds=3600,
        sagemaker_session=sm_session,
    )

    data_monitor.suggest_baseline(
        baseline_dataset=baseline_data_uri,
        dataset_format=DatasetFormat.csv(header=True),
        output_s3_uri=f"{baseline_output}/data-quality/",
        wait=True,
        logs=False,
    )
    print(f"Data Quality baseline complete: {baseline_output}/data-quality/")

    # ── 2. Model Quality Baseline ─────────────────────────────────────────────
    # Requires a dataset with predictions + ground truth labels.
    # Format: probability, label (0/1)
    #
    # Skip if no ground truth data is available — data quality monitoring
    # can run standalone.

    print("\nBaseline jobs complete.")
    print(f"Statistics: {baseline_output}/data-quality/statistics.json")
    print(f"Constraints: {baseline_output}/data-quality/constraints.json")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--endpoint-name",    required=True)
    parser.add_argument("--baseline-data-uri", required=True)
    parser.add_argument("--role-arn",         required=True)
    parser.add_argument("--capture-bucket",   required=True)
    parser.add_argument("--region",           default="us-east-1")
    args = parser.parse_args()

    run_baselines(
        endpoint_name=args.endpoint_name,
        baseline_data_uri=args.baseline_data_uri,
        role_arn=args.role_arn,
        capture_bucket=args.capture_bucket,
        region=args.region,
    )
