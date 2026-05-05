# Model Monitoring Platform

Production ML observability platform on AWS. Deploys SageMaker Model Monitor to detect data drift and prediction drift on live endpoints, ships all metrics to CloudWatch dashboards, and triggers automated retraining via Step Functions + EventBridge whenever drift thresholds are exceeded.

## Architecture

```
SageMaker Endpoint (live inference)
        │
        │  capture traffic samples (request + response)
        ▼
  S3 Data Capture Bucket
        │
        ▼
  SageMaker Model Monitor
        ├── DataQualityMonitor  — input feature drift vs. baseline
        └── ModelQualityMonitor — prediction drift vs. ground truth
        │
        │  violations.json → CloudWatch metrics
        ▼
  CloudWatch Alarms
        │
        │  threshold breached (drift > 0.3)
        ▼
  EventBridge Rule
        │
        ▼
  Step Functions — Retraining Workflow
        ├── Step 1: Start SageMaker Pipeline (retraining)
        ├── Step 2: Wait for completion
        ├── Step 3: Evaluate new model
        └── Step 4: Auto-deploy if better / SNS alert if worse
        │
  CloudWatch Dashboard
    — drift scores (data quality + prediction quality)
    — endpoint latency (P50, P90, P99)
    — invocation counts + errors
    — retraining history
```

## Monitors

| Monitor | Type | Metric | Alert Threshold |
|---|---|---|---|
| Data Quality | Feature distribution drift | Violations count | > 0 |
| Model Quality | Prediction accuracy drift | F1 degradation | > 20% relative |

## Stack

| Layer | Service |
|---|---|
| Live Monitoring | Amazon SageMaker Model Monitor |
| Metrics & Alarms | Amazon CloudWatch |
| Event Routing | Amazon EventBridge |
| Retraining Orchestration | AWS Step Functions |
| Alerting | Amazon SNS |
| Infrastructure | Terraform |

## Project Structure

```
model-monitoring-platform/
├── monitoring/
│   ├── setup_monitors.py        # Deploy data quality + model quality monitors
│   ├── baseline.py              # Run baseline jobs against training data
│   └── check_violations.py      # Query and display latest violations
├── step_functions/
│   └── retraining_workflow.json # Step Functions state machine definition
├── terraform/
│   ├── providers.tf
│   ├── variables.tf
│   ├── main.tf                  # S3, IAM, CloudWatch, EventBridge, SNS, Step Functions
│   └── outputs.tf
└── README.md
```

## Deployment

### 1. Provision infrastructure

```bash
cd terraform/
terraform init
terraform apply
```

### 2. Create monitoring baselines

```bash
# Run against your training data baseline (S3 URI of training dataset)
python monitoring/baseline.py \
  --endpoint-name $(terraform output -raw endpoint_name) \
  --baseline-data-uri s3://your-bucket/data/train.csv \
  --role-arn $(terraform output -raw sagemaker_role_arn) \
  --capture-bucket $(terraform output -raw capture_bucket)
```

### 3. Deploy monitors

```bash
python monitoring/setup_monitors.py \
  --endpoint-name $(terraform output -raw endpoint_name) \
  --role-arn $(terraform output -raw sagemaker_role_arn) \
  --capture-bucket $(terraform output -raw capture_bucket)
```

### 4. Check violations

```bash
python monitoring/check_violations.py \
  --endpoint-name $(terraform output -raw endpoint_name)
```

### 5. View the dashboard

```bash
aws cloudwatch get-dashboard \
  --dashboard-name $(terraform output -raw dashboard_name)

# Or open directly in console:
echo "https://console.aws.amazon.com/cloudwatch/home?region=us-east-1#dashboards:name=$(terraform output -raw dashboard_name)"
```

## Architecture Decisions

- **SageMaker Model Monitor over custom metric collection:** Native integration with endpoint data capture, pre-built constraint/statistics baselines, and auto-scheduled monitoring jobs eliminate hundreds of lines of custom drift detection code.
- **EventBridge → Step Functions over Lambda chains:** Step Functions provides built-in wait states (polling for SageMaker pipeline completion), retry logic, and full execution history — critical for a retraining workflow that can run 30+ minutes.
- **Separate data quality and model quality monitors:** Data quality catches input distribution shift immediately (no ground truth needed); model quality requires ground truth labels merged later. Running both gives early warnings on input drift before prediction quality degrades.
