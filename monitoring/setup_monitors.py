"""
Deploy hourly data quality monitoring schedule on a SageMaker endpoint.

Assumes baseline jobs have already been run (see baseline.py).
"""

import argparse

import boto3
import sagemaker
from sagemaker.model_monitor import (
    CronExpressionGenerator,
    DefaultModelMonitor,
    MonitoringOutput,
)
from sagemaker.model_monitor.dataset_format import DatasetFormat
from sagemaker.session import Session


def setup_monitors(endpoint_name: str, role_arn: str, capture_bucket: str, region: str):
    boto_sess   = boto3.Session(region_name=region)
    sm_session  = Session(boto_session=boto_sess)

    baseline_s3  = f"s3://{capture_bucket}/baselines/data-quality"
    reports_s3   = f"s3://{capture_bucket}/reports/data-quality"
    capture_s3   = f"s3://{capture_bucket}/capture/{endpoint_name}"

    # ── Data Quality Monitor ──────────────────────────────────────────────────

    data_monitor = DefaultModelMonitor(
        role=role_arn,
        instance_count=1,
        instance_type="ml.m5.large",
        volume_size_in_gb=20,
        max_runtime_in_seconds=3600,
        sagemaker_session=sm_session,
    )

    data_monitor.create_monitoring_schedule(
        monitor_schedule_name=f"{endpoint_name}-data-quality",
        endpoint_input=endpoint_name,
        record_preprocessor_script=None,
        post_analytics_processor_script=None,
        output_s3_uri=reports_s3,
        statistics=f"{baseline_s3}/statistics.json",
        constraints=f"{baseline_s3}/constraints.json",
        schedule_cron_expression=CronExpressionGenerator.hourly(),
        enable_cloudwatch_metrics=True,
    )

    print(f"Data quality monitor created: {endpoint_name}-data-quality")
    print(f"Reports will be written to: {reports_s3}")
    print(f"CloudWatch metrics: /aws/sagemaker/Endpoints/data-metrics")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--endpoint-name",  required=True)
    parser.add_argument("--role-arn",       required=True)
    parser.add_argument("--capture-bucket", required=True)
    parser.add_argument("--region",         default="us-east-1")
    args = parser.parse_args()

    setup_monitors(
        endpoint_name=args.endpoint_name,
        role_arn=args.role_arn,
        capture_bucket=args.capture_bucket,
        region=args.region,
    )
