#!/usr/bin/env bash
# Sets the one-time AWS schedule that tears the cluster down, replacing any earlier one.
# When it fires, it starts the CodeBuild project sno-lab-teardown, then deletes itself.
# Usage: set-timer.sh <unix time to fire> <the cluster's created-at>
set -euo pipefail
AT=$1
CREATED_AT=$2
NAME=sno-lab-teardown
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
WHEN=$(date -u -d "@$AT" +%Y-%m-%dT%H:%M:%S)

# The build only destroys the cluster whose created-at matches, so a rebuilt cluster is left alone.
# Scheduler's universal target takes the StartBuild parameters in PascalCase, like the AWS SDKs.
INPUT=$(jq -nc --arg c "$CREATED_AT" --arg v "${OCP_VERSION:-stable}" '{
  ProjectName: "sno-lab-teardown",
  EnvironmentVariablesOverride: [
    {Name: "EXPECT_CREATED_AT", Value: $c, Type: "PLAINTEXT"},
    {Name: "OCP_VERSION", Value: $v, Type: "PLAINTEXT"}]}')
TARGET=$(jq -nc --arg role "arn:aws:iam::$ACCOUNT:role/sno-lab-teardown-scheduler" --arg input "$INPUT" \
  '{Arn: "arn:aws:scheduler:::aws-sdk:codebuild:startBuild", RoleArn: $role, Input: $input}')

aws scheduler delete-schedule --name "$NAME" >/dev/null 2>&1 || true
aws scheduler create-schedule --name "$NAME" \
  --schedule-expression "at($WHEN)" --schedule-expression-timezone UTC \
  --flexible-time-window Mode=OFF --action-after-completion DELETE \
  --target "$TARGET" >/dev/null
echo "Teardown set for $WHEN UTC."
