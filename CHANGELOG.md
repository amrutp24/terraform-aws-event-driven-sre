# Changelog

All notable changes to this module are recorded here. The format is based on
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the module follows
[Semantic Versioning](https://semver.org/). New entries are written by
release-please from conventional commit titles.

## [1.2.0](https://github.com/amrutp24/terraform-aws-event-driven-sre/releases/tag/v1.2.0) (2026-12-30)

### Added

- CloudWatch alarms on the pipeline (`create_alarms`, on by default): alert_ingest errors and throttles, runbook_action throttles, webhook 5xx responses, messages in the dead-letter queue and incident recorder failures. They notify the alerts topic, or `alarm_topic_arns`. The names are in the `alarm_names` output.
- A CloudWatch dashboard for the pipeline (`create_dashboard`, on by default), named in the `dashboard_name` output.
- X-Ray tracing on the webhook, both Lambdas and both state machines (`enable_tracing`, on by default).
- Webhook access logs (`webhook_access_logs`, off by default), and `manage_api_gateway_account` for accounts with no API Gateway CloudWatch role.

### Changed

- The module's KMS key policy and SNS topic policies now let CloudWatch alarms publish. With `create_kms_key = false`, your own key needs `kms:Decrypt` and `kms:GenerateDataKey*` for `cloudwatch.amazonaws.com`, or set `create_alarms = false`.
- Dependency updates: gunicorn 27 in the demo app, boto3 and the test libraries, and the pinned GitHub Actions.

## [1.1.0](https://github.com/amrutp24/terraform-aws-event-driven-sre/releases/tag/v1.1.0) (2026-12-27)

### Added

- `remediation_cooldown_seconds` (default 900). The runbook won't run the same action on the same deployment or node again inside this time; an alert that fires again within it is escalated. 0 turns the cooldown off.

## [1.0.0](https://github.com/amrutp24/terraform-aws-event-driven-sre/releases/tag/v1.0.0) (2026-10-24)

First release of the module.

### Added

- `POST /webhook` on an API Gateway REST API for Alertmanager and Datadog alerts, with a JSON schema, API keys, throttling, and an optional private endpoint.
- The `alert-ingest` Lambda, which validates and normalizes alerts, gives each one a stable incident id, and puts `incident.created` and `incident.resolved` events on a custom EventBridge bus.
- EventBridge rules to an incident recorder (an Express state machine writing to DynamoDB), SNS, the runbook state machine and CloudWatch Logs, with retries, an SQS dead-letter queue and a 7 day archive.
- A Step Functions runbook that claims each incident once, runs the action routed for the alert (`degrade`, `restart`, `scale`, `degrade_or_scale`, `drain_node`), waits for the alert to resolve, and records the MTTR or escalates.
- The `runbook-action` Lambda, which runs in the VPC and acts on the cluster through the Kubernetes API with an EKS token signed by its own role, limited to `remediation_namespaces` and `remediation_max_replicas`.
- An EKS access entry for the Lambda's role, and the matching RBAC as the `rbac_manifest` output.
- A KMS key for the table, topics, queue and log groups (or bring your own), email subscriptions, and an optional second topic in the AWS Chatbot format for Slack or Teams.
- `examples/complete` (VPC, EKS, IRSA, ECR, CloudTrail, a demo app with Prometheus alerting and deploy scripts) and `examples/existing-cluster`.
