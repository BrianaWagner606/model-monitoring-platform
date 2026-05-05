"""
Query latest monitoring violations and print a summary.
"""

import argparse
import json
from datetime import datetime, timedelta, timezone

import boto3


def check_violations(endpoint_name: str, region: str, lookback_hours: int = 24):
    sm = boto3.client("sagemaker", region_name=region)
    s3 = boto3.client("s3", region_name=region)

    schedule_name = f"{endpoint_name}-data-quality"

    try:
        resp = sm.list_monitoring_executions(
            MonitoringScheduleName=schedule_name,
            SortBy="ScheduledTime",
            SortOrder="Descending",
            MaxResults=5,
        )
    except sm.exceptions.ResourceNotFound:
        print(f"Monitor schedule '{schedule_name}' not found.")
        return

    executions = resp.get("MonitoringExecutionSummaries", [])
    if not executions:
        print("No monitoring executions found.")
        return

    print(f"\nLatest executions for '{schedule_name}':\n")
    for ex in executions:
        status      = ex.get("MonitoringExecutionStatus", "Unknown")
        sched_time  = ex.get("ScheduledTime", "")
        failure_msg = ex.get("FailureReason", "")
        output_uri  = ex.get("ProcessingJobArn", "")

        print(f"  Scheduled: {sched_time}  |  Status: {status}")
        if failure_msg:
            print(f"  Failure: {failure_msg}")

    # ── CloudWatch drift metrics ──────────────────────────────────────────────

    cw = boto3.client("cloudwatch", region_name=region)
    end_time   = datetime.now(timezone.utc)
    start_time = end_time - timedelta(hours=lookback_hours)

    print(f"\nCloudWatch drift metrics (last {lookback_hours}h):\n")
    metrics_to_check = ["feature_baseline_drift_distance", "violations_count"]
    for metric in metrics_to_check:
        try:
            resp = cw.get_metric_statistics(
                Namespace="aws/sagemaker/Endpoints/data-metrics",
                MetricName=metric,
                Dimensions=[{"Name": "Endpoint", "Value": endpoint_name}],
                StartTime=start_time,
                EndTime=end_time,
                Period=3600,
                Statistics=["Maximum"],
            )
            datapoints = sorted(resp.get("Datapoints", []), key=lambda x: x["Timestamp"])
            if datapoints:
                latest = datapoints[-1]
                print(f"  {metric}: {latest['Maximum']:.4f} @ {latest['Timestamp']}")
            else:
                print(f"  {metric}: no data")
        except Exception as e:
            print(f"  {metric}: error — {e}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--endpoint-name", required=True)
    parser.add_argument("--region",        default="us-east-1")
    parser.add_argument("--hours",         type=int, default=24)
    args = parser.parse_args()

    check_violations(args.endpoint_name, args.region, args.hours)
