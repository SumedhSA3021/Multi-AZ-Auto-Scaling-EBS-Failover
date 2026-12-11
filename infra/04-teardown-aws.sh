#!/usr/bin/env bash
set -euo pipefail

export MSYS_NO_PATHCONV=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE_FILE="${SCRIPT_DIR}/.deployed-resources.env"

if [[ -f "$STATE_FILE" ]]; then
  set -a
  source <(tr -d '\r' < "$STATE_FILE")
  set +a
fi

AWS_PROFILE="${AWS_PROFILE:-stratapulse}"
AWS_REGION="${AWS_REGION:-ap-southeast-2}"
ASG_NAME="${ASG_NAME:-stratapulse-asg}"
LT_NAME="${LT_NAME:-stratapulse-app-lt}"
ECR_REPO="${ECR_REPO:-stratapulse}"
DB_PASSWORD_PARAM="${DB_PASSWORD_PARAM:-/stratapulse/db-password}"
APP_ROLE_NAME="${APP_ROLE_NAME:-stratapulse-app-role}"
APP_PROFILE_NAME="${APP_PROFILE_NAME:-stratapulse-app-profile}"
DB_ROLE_NAME="${DB_ROLE_NAME:-stratapulse-db-role}"
DB_PROFILE_NAME="${DB_PROFILE_NAME:-stratapulse-db-profile}"
DLM_ROLE_NAME="${DLM_ROLE_NAME:-stratapulse-dlm-role}"

DELETE_STORAGE="${DELETE_STORAGE:-}"
if [[ "${1:-}" == "--delete-storage" ]]; then
  DELETE_STORAGE="yes"
fi

aws_cmd() {
  aws --profile "$AWS_PROFILE" --region "$AWS_REGION" "$@" | tr -d '\r'
}

echo "Starting StrataPulse teardown (profile=${AWS_PROFILE}, region=${AWS_REGION})..."

if aws_cmd autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" --query 'AutoScalingGroups[0].AutoScalingGroupName' --output text 2>/dev/null | grep -q "$ASG_NAME"; then
  echo "[1/8] Scaling Auto Scaling Group '${ASG_NAME}' to 0 and deleting..."
  aws_cmd autoscaling update-auto-scaling-group \
    --auto-scaling-group-name "$ASG_NAME" \
    --min-size 0 --desired-capacity 0 --max-size 0 >/dev/null 2>&1 || true
  aws_cmd autoscaling delete-auto-scaling-group \
    --auto-scaling-group-name "$ASG_NAME" --force-delete >/dev/null 2>&1 || true

  for _ in $(seq 1 30); do
    if ! aws_cmd autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" --query 'AutoScalingGroups[0].AutoScalingGroupName' --output text 2>/dev/null | grep -q "$ASG_NAME"; then
      break
    fi
    sleep 10
  done
fi

echo "[2/8] Deleting ALB Listener, Load Balancer, and Target Group..."
if [[ -n "${LISTENER_ARN:-}" ]]; then
  aws_cmd elbv2 delete-listener --listener-arn "$LISTENER_ARN" >/dev/null 2>&1 || true
fi
if [[ -n "${ALB_ARN:-}" ]]; then
  aws_cmd elbv2 delete-load-balancer --load-balancer-arn "$ALB_ARN" >/dev/null 2>&1 || true
  aws_cmd elbv2 wait load-balancers-deleted --load-balancer-arns "$ALB_ARN" 2>/dev/null || sleep 20
fi
if [[ -n "${TG_ARN:-}" ]]; then
  for _ in $(seq 1 12); do
    if aws_cmd elbv2 delete-target-group --target-group-arn "$TG_ARN" >/dev/null 2>&1; then
      break
    fi
    sleep 5
  done
fi

echo "[3/8] Deleting Launch Template '${LT_NAME}'..."
aws_cmd ec2 delete-launch-template --launch-template-name "$LT_NAME" >/dev/null 2>&1 || true

echo "[4/8] Terminating Stateful DB EC2 instance..."
if [[ -n "${DB_INSTANCE_ID:-}" ]]; then
  aws_cmd ec2 terminate-instances --instance-ids "$DB_INSTANCE_ID" >/dev/null 2>&1 || true
  aws_cmd ec2 wait instance-terminated --instance-ids "$DB_INSTANCE_ID" 2>/dev/null || true
fi

if [[ -n "${DLM_POLICY_ID:-}" ]]; then
  echo "[5/8] Deleting DLM Snapshot Policy '${DLM_POLICY_ID}'..."
  aws_cmd dlm delete-lifecycle-policy --policy-id "$DLM_POLICY_ID" >/dev/null 2>&1 || true
fi

echo "[6/8] Deleting Security Groups..."
for sg in "${DB_SG_ID:-}" "${APP_SG_ID:-}" "${ALB_SG_ID:-}"; do
  if [[ -n "$sg" ]]; then
    for _ in $(seq 1 18); do
      if aws_cmd ec2 delete-security-group --group-id "$sg" >/dev/null 2>&1; then
        break
      fi
      sleep 10
    done
  fi
done

echo "[7/8] Deleting SSM Parameter and IAM Roles / Instance Profiles..."
aws_cmd ssm delete-parameter --name "$DB_PASSWORD_PARAM" >/dev/null 2>&1 || true

cleanup_iam() {
  local role_name="$1"
  local profile_name="$2"
  if [[ -n "$profile_name" ]]; then
    aws_cmd iam remove-role-from-instance-profile --instance-profile-name "$profile_name" --role-name "$role_name" >/dev/null 2>&1 || true
    aws_cmd iam delete-instance-profile --instance-profile-name "$profile_name" >/dev/null 2>&1 || true
  fi
  for p_name in $(aws_cmd iam list-role-policies --role-name "$role_name" --query 'PolicyNames[]' --output text 2>/dev/null || true); do
    aws_cmd iam delete-role-policy --role-name "$role_name" --policy-name "$p_name" >/dev/null 2>&1 || true
  done
  for p_arn in $(aws_cmd iam list-attached-role-policies --role-name "$role_name" --query 'AttachedPolicies[].PolicyArn' --output text 2>/dev/null || true); do
    aws_cmd iam detach-role-policy --role-name "$role_name" --policy-arn "$p_arn" >/dev/null 2>&1 || true
  done
  aws_cmd iam delete-role --role-name "$role_name" >/dev/null 2>&1 || true
}

cleanup_iam "$APP_ROLE_NAME" "$APP_PROFILE_NAME"
cleanup_iam "$DB_ROLE_NAME" "$DB_PROFILE_NAME"
cleanup_iam "$DLM_ROLE_NAME" ""

echo "[8/8] Persistent Storage Cleanup Prompt (EBS Volume, Snapshots, ECR Repository)..."
if [[ -z "$DELETE_STORAGE" ]]; then
  REPLY="n"
  read -r -p "Delete persistent EBS volume (${EBS_VOLUME_ID:-none}), snapshots, and ECR repo (${ECR_REPO})? [y/N]: " REPLY || REPLY="n"
  if [[ "$REPLY" =~ ^[Yy]$ ]]; then
    DELETE_STORAGE="yes"
  fi
fi

if [[ "$DELETE_STORAGE" == "yes" ]]; then
  if [[ -n "${EBS_VOLUME_ID:-}" ]]; then
    aws_cmd ec2 wait volume-available --volume-ids "$EBS_VOLUME_ID" 2>/dev/null || true
    aws_cmd ec2 delete-volume --volume-id "$EBS_VOLUME_ID" >/dev/null 2>&1 || true
    echo "Deleted EBS volume: ${EBS_VOLUME_ID}"
  fi

  for snap_id in $(aws_cmd ec2 describe-snapshots --owner-ids self --filters Name=tag:Project,Values=StrataPulse --query 'Snapshots[].SnapshotId' --output text 2>/dev/null || true); do
    aws_cmd ec2 delete-snapshot --snapshot-id "$snap_id" >/dev/null 2>&1 || true
    echo "Deleted EBS snapshot: ${snap_id}"
  done

  aws_cmd ecr delete-repository --repository-name "$ECR_REPO" --force >/dev/null 2>&1 || true
  echo "Deleted ECR repository: ${ECR_REPO}"
else
  echo "Preserved EBS volume (${EBS_VOLUME_ID:-none}), snapshots, and ECR repo (${ECR_REPO})."
fi

rm -f "$STATE_FILE"
echo "StrataPulse teardown complete."
