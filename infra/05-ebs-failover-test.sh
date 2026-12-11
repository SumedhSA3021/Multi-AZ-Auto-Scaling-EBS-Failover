#!/usr/bin/env bash
set -euo pipefail

export MSYS_NO_PATHCONV=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
STATE_FILE="${SCRIPT_DIR}/.deployed-resources.env"
TMP_DB_USERDATA="${SCRIPT_DIR}/.db-failover-userdata.tmp.sh"
SUSPENDED_ASG=0
cleanup() {
  rm -f "$TMP_DB_USERDATA"
  if [[ "$SUSPENDED_ASG" == "1" && -n "${ASG_NAME:-}" ]]; then
    aws --profile "$AWS_PROFILE" --region "$AWS_REGION" autoscaling resume-processes \
      --auto-scaling-group-name "$ASG_NAME" \
      --scaling-processes ReplaceUnhealthy >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

if [[ ! -f "$STATE_FILE" ]]; then
  echo "Missing ${STATE_FILE}. Run infra/03-deploy-aws.sh first."
  exit 1
fi

set -a
source <(tr -d '\r' < "$STATE_FILE")
set +a

aws_cmd() {
  aws --profile "$AWS_PROFILE" --region "$AWS_REGION" "$@" | tr -d '\r'
}

render_userdata_plain() {
  local template_file="$1"
  shift
  local content
  content="$(tr -d '\r' < "$template_file")"
  while [[ $# -gt 1 ]]; do
    local key="$1"
    local val="$2"
    content="${content//${key}/${val}}"
    shift 2
  done
  printf '%s\n' "$content"
}

echo "[1/6] Reading baseline Persistent Requests count from ${ALB_URL}/api/telemetry..."
BEFORE_JSON="$(curl -fsS "${ALB_URL}/api/telemetry")"
BEFORE_HITS="$(echo "$BEFORE_JSON" | sed -n 's/.*"total_hits":[[:space:]]*\([0-9]*\).*/\1/p')"
echo "Baseline total_hits before DB EC2 termination: ${BEFORE_HITS}"

echo "[2/6] Terminating Stateful DB EC2 instance (${DB_INSTANCE_ID})..."
if [[ -n "${ASG_NAME:-}" ]]; then
  aws_cmd autoscaling suspend-processes \
    --auto-scaling-group-name "$ASG_NAME" \
    --scaling-processes ReplaceUnhealthy >/dev/null 2>&1 || true
  SUSPENDED_ASG=1
fi
aws_cmd ec2 terminate-instances --instance-ids "$DB_INSTANCE_ID" >/dev/null
aws_cmd ec2 wait instance-terminated --instance-ids "$DB_INSTANCE_ID"

echo "[3/6] Verifying secondary EBS volume (${EBS_VOLUME_ID}) survived termination..."
aws_cmd ec2 wait volume-available --volume-ids "$EBS_VOLUME_ID"
VOL_STATE="$(aws_cmd ec2 describe-volumes --volume-ids "$EBS_VOLUME_ID" --query 'Volumes[0].State' --output text)"
echo "Surviving EBS Volume ${EBS_VOLUME_ID} state: ${VOL_STATE}"

echo "[4/6] Launching replacement DB EC2 in ${DB_AZ} reusing private IP ${DB_PRIVATE_IP}..."
render_userdata_plain "${SCRIPT_DIR}/01-db-ebs-setup.sh" \
  "__AWS_REGION__" "$AWS_REGION" \
  "__VPC_CIDR__" "$VPC_CIDR" \
  "__DB_NAME__" "$DB_NAME" \
  "__DB_USER__" "$DB_USER" \
  "__DB_PASSWORD_PARAM__" "$DB_PASSWORD_PARAM" > "$TMP_DB_USERDATA"

KEY_ARGS=()
if [[ -n "${KEY_PAIR_NAME:-}" ]]; then
  KEY_ARGS+=(--key-name "$KEY_PAIR_NAME")
fi

NEW_DB_INSTANCE_ID="$(cd "$REPO_ROOT" && aws_cmd ec2 run-instances \
  --image-id "$AMI_ID" \
  --instance-type t3.micro \
  --credit-specification CpuCredits=unlimited \
  --subnet-id "$DB_SUBNET_ID" \
  --private-ip-address "$DB_PRIVATE_IP" \
  --security-group-ids "$DB_SG_ID" \
  --iam-instance-profile "Name=${DB_PROFILE_NAME}" \
  --metadata-options "HttpEndpoint=enabled,HttpTokens=required,HttpPutResponseHopLimit=1" \
  --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeType":"gp3","Encrypted":true,"DeleteOnTermination":true}}]' \
  --user-data "file://infra/.db-failover-userdata.tmp.sh" \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=stratapulse-db-ec2},{Key=Project,Value=StrataPulse}]" \
  "${KEY_ARGS[@]}" \
  --query 'Instances[0].InstanceId' --output text)"
rm -f "$TMP_DB_USERDATA"

aws_cmd ec2 wait instance-running --instance-ids "$NEW_DB_INSTANCE_ID"
echo "Replacement DB EC2 running: ${NEW_DB_INSTANCE_ID} (${DB_PRIVATE_IP})"

echo "[5/6] Reattaching surviving EBS volume (${EBS_VOLUME_ID}) with DeleteOnTermination=false..."
aws_cmd ec2 attach-volume \
  --volume-id "$EBS_VOLUME_ID" \
  --instance-id "$NEW_DB_INSTANCE_ID" \
  --device /dev/sdf >/dev/null
aws_cmd ec2 wait volume-in-use --volume-ids "$EBS_VOLUME_ID"
aws_cmd ec2 modify-instance-attribute \
  --instance-id "$NEW_DB_INSTANCE_ID" \
  --block-device-mappings '[{"DeviceName":"/dev/sdf","Ebs":{"DeleteOnTermination":false}}]'

sed -i "s|^DB_INSTANCE_ID=.*|DB_INSTANCE_ID=${NEW_DB_INSTANCE_ID}|" "$STATE_FILE"

echo "[6/6] Waiting for PostgreSQL recovery and verifying zero data loss..."
RECOVERED=0
for attempt in $(seq 1 40); do
  HTTP_CODE="$(curl -s --max-time 5 -w '\n%{http_code}' "${ALB_URL}/api/health" 2>/dev/null | tail -n 1 | tr -d '\r' || echo "000")"
  echo "  [Attempt ${attempt}/40] /api/health HTTP=${HTTP_CODE}"
  if [[ "$HTTP_CODE" == "200" ]]; then
    RECOVERED=1
    break
  fi
  sleep 10
done

if [[ "$RECOVERED" -ne 1 ]]; then
  echo "Database failed to recover within timeout."
  exit 1
fi

AFTER_JSON="$(curl -fsS "${ALB_URL}/api/telemetry")"
AFTER_HITS="$(echo "$AFTER_JSON" | sed -n 's/.*"total_hits":[[:space:]]*\([0-9]*\).*/\1/p')"
echo "Recovered total_hits after EBS failover: ${AFTER_HITS} (previous: ${BEFORE_HITS})"

if [[ "$AFTER_HITS" -lt "$BEFORE_HITS" ]]; then
  echo "FAIL: Request log count dropped after failover."
  exit 1
fi

echo "PASS: EBS failover completed with zero data loss."
