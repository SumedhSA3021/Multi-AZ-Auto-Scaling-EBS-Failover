#!/usr/bin/env bash
set -euo pipefail

export MSYS_NO_PATHCONV=1

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [[ -f "${SCRIPT_DIR}/.env.deploy" ]]; then
  set -a
  source <(tr -d '\r' < "${SCRIPT_DIR}/.env.deploy")
  set +a
fi

AWS_PROFILE="${AWS_PROFILE:-stratapulse}"
AWS_REGION="${AWS_REGION:-ap-southeast-2}"
ECR_REPO="${ECR_REPO:-stratapulse}"
DB_NAME="${DB_NAME:-stratapulse}"
DB_USER="${DB_USER:-stratapulse}"
DB_PASSWORD_PARAM="${DB_PASSWORD_PARAM:-/stratapulse/db-password}"
[[ "$DB_PASSWORD_PARAM" == /* ]] || DB_PASSWORD_PARAM="/${DB_PASSWORD_PARAM}"
KEY_PAIR_NAME="${KEY_PAIR_NAME:-}"
PROJECT_TAG="StrataPulse"

TMP_DB_USERDATA="${SCRIPT_DIR}/.db-userdata.tmp.sh"
TMP_DOCKER_CFG="${SCRIPT_DIR}/.docker-cfg.tmp"
trap 'rm -rf "$TMP_DB_USERDATA" "$TMP_DOCKER_CFG"' EXIT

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

render_userdata_b64() {
  render_userdata_plain "$@" | base64 | tr -d '\r\n'
}

generate_password() {
  if command -v openssl >/dev/null 2>&1; then
    openssl rand -base64 36 | tr -dc 'A-Za-z0-9' | head -c 28
  else
    LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom | head -c 28
  fi
}

echo "[1/11] Verifying AWS caller identity (profile=${AWS_PROFILE}, region=${AWS_REGION})..."
ACCOUNT_ID="$(aws_cmd sts get-caller-identity --query 'Account' --output text)"
echo "Verified AWS Account/Project: ${ACCOUNT_ID}"

ECR_REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
IMAGE_TAG="${IMAGE_TAG:-v$(date -u +%Y%m%d%H%M%S)}"
ECR_IMAGE_URI="${ECR_REGISTRY}/${ECR_REPO}:${IMAGE_TAG}"
ECR_LATEST_URI="${ECR_REGISTRY}/${ECR_REPO}:latest"

echo "[2/11] Ensuring private Amazon ECR repository '${ECR_REPO}'..."
if ! aws_cmd ecr describe-repositories --repository-names "$ECR_REPO" >/dev/null 2>&1; then
  aws_cmd ecr create-repository \
    --repository-name "$ECR_REPO" \
    --image-scanning-configuration scanOnPush=true \
    --encryption-configuration encryptionType=AES256 \
    --tags Key=Project,Value="$PROJECT_TAG" >/dev/null
fi

if [[ "${SKIP_DOCKER_BUILD:-0}" == "1" ]]; then
  echo "[3/11] Verifying existing image '${ECR_IMAGE_URI}' in ECR (SKIP_DOCKER_BUILD=1)..."
  aws_cmd ecr describe-images --repository-name "$ECR_REPO" --image-ids imageTag="$IMAGE_TAG" >/dev/null
  echo "Verified existing ECR image: ${ECR_IMAGE_URI}"
else
  echo "[3/11] Building multi-stage Linux/amd64 container image and pushing to ECR..."
  (
    cd "$REPO_ROOT"
    CURRENT_DOCKER_HOST="$(docker context inspect --format '{{.Endpoints.docker.Host}}' 2>/dev/null | tr -d '\r' || true)"
    docker build --platform linux/amd64 -f docker/Dockerfile -t "$ECR_IMAGE_URI" -t "$ECR_LATEST_URI" .
    rm -rf ./infra/.docker-cfg.tmp
    ECR_PW="$(aws_cmd ecr get-login-password)"
    ECR_AUTH_B64="$(printf 'AWS:%s' "$ECR_PW" | base64 | tr -d '\r\n')"
    unset ECR_PW
    (umask 077 && mkdir -p ./infra/.docker-cfg.tmp && printf '{"auths":{"%s":{"auth":"%s"}}}\n' "$ECR_REGISTRY" "$ECR_AUTH_B64" > ./infra/.docker-cfg.tmp/config.json)
    unset ECR_AUTH_B64
    if [[ -n "$CURRENT_DOCKER_HOST" ]]; then
      DOCKER_CONFIG="./infra/.docker-cfg.tmp" DOCKER_HOST="$CURRENT_DOCKER_HOST" docker push "$ECR_IMAGE_URI"
      DOCKER_CONFIG="./infra/.docker-cfg.tmp" DOCKER_HOST="$CURRENT_DOCKER_HOST" docker push "$ECR_LATEST_URI"
    else
      DOCKER_CONFIG="./infra/.docker-cfg.tmp" docker push "$ECR_IMAGE_URI"
      DOCKER_CONFIG="./infra/.docker-cfg.tmp" docker push "$ECR_LATEST_URI"
    fi
    rm -rf ./infra/.docker-cfg.tmp
  )
  echo "Pushed image: ${ECR_IMAGE_URI}"

  if [[ "${DOCKER_STOP_AFTER_PUSH:-0}" == "1" ]]; then
    echo "Cleaning up local compose stack/images and stopping Docker Desktop to free RAM..."
    (cd "$REPO_ROOT" && docker compose -f docker/docker-compose.yml down -v --remove-orphans >/dev/null 2>&1 || true)
    docker rmi "$ECR_IMAGE_URI" "$ECR_LATEST_URI" >/dev/null 2>&1 || true
    docker image prune -f >/dev/null 2>&1 || true
    docker desktop stop >/dev/null 2>&1 || true
  fi
fi

echo "[4/11] Storing database credentials securely in SSM Parameter Store (${DB_PASSWORD_PARAM})..."
if [[ -z "${DB_PASSWORD:-}" ]]; then
  EXISTING_PW="$(aws_cmd ssm get-parameter --name "$DB_PASSWORD_PARAM" --with-decryption --query 'Parameter.Value' --output text 2>/dev/null || true)"
  if [[ -n "$EXISTING_PW" && "$EXISTING_PW" != "None" ]]; then
    DB_PASSWORD="$EXISTING_PW"
  else
    DB_PASSWORD="$(generate_password)"
  fi
fi

aws_cmd ssm put-parameter \
  --name "$DB_PASSWORD_PARAM" \
  --type SecureString \
  --value "$DB_PASSWORD" \
  --overwrite >/dev/null

echo "[5/11] Creating least-privilege IAM roles and EC2 instance profiles..."
EC2_TRUST_POLICY='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"ec2.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
SSM_PARAM_ARN="arn:aws:ssm:${AWS_REGION}:${ACCOUNT_ID}:parameter${DB_PASSWORD_PARAM}"
SSM_INLINE_POLICY="{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Action\":[\"ssm:GetParameter\"],\"Resource\":\"${SSM_PARAM_ARN}\"}]}"

ensure_instance_profile() {
  local role_name="$1"
  local profile_name="$2"
  shift 2

  if ! aws_cmd iam get-role --role-name "$role_name" >/dev/null 2>&1; then
    aws_cmd iam create-role \
      --role-name "$role_name" \
      --assume-role-policy-document "$EC2_TRUST_POLICY" \
      --tags Key=Project,Value="$PROJECT_TAG" >/dev/null
  fi

  for policy_arn in "$@"; do
    aws_cmd iam attach-role-policy --role-name "$role_name" --policy-arn "$policy_arn"
  done

  aws_cmd iam put-role-policy \
    --role-name "$role_name" \
    --policy-name "stratapulse-ssm-read" \
    --policy-document "$SSM_INLINE_POLICY"

  if ! aws_cmd iam get-instance-profile --instance-profile-name "$profile_name" >/dev/null 2>&1; then
    aws_cmd iam create-instance-profile --instance-profile-name "$profile_name" >/dev/null
  fi

  local attached_role
  attached_role="$(aws_cmd iam get-instance-profile --instance-profile-name "$profile_name" --query 'InstanceProfile.Roles[0].RoleName' --output text 2>/dev/null || true)"
  if [[ "$attached_role" != "$role_name" ]]; then
    aws_cmd iam add-role-to-instance-profile \
      --instance-profile-name "$profile_name" \
      --role-name "$role_name"
  fi
}

APP_ROLE_NAME="stratapulse-app-role"
APP_PROFILE_NAME="stratapulse-app-profile"
DB_ROLE_NAME="stratapulse-db-role"
DB_PROFILE_NAME="stratapulse-db-profile"

ensure_instance_profile "$APP_ROLE_NAME" "$APP_PROFILE_NAME" \
  "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly" \
  "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"

ensure_instance_profile "$DB_ROLE_NAME" "$DB_PROFILE_NAME" \
  "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"

sleep 10

echo "[6/11] Resolving Default VPC, public subnets, and latest Amazon Linux 2023 AMI..."
VPC_ID="$(aws_cmd ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
VPC_CIDR="$(aws_cmd ec2 describe-vpcs --vpc-ids "$VPC_ID" --query 'Vpcs[0].CidrBlock' --output text)"
AMI_ID="$(aws_cmd ssm get-parameter --name /aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 --query 'Parameter.Value' --output text)"

mapfile -t SUBNET_ROWS < <(aws_cmd ec2 describe-subnets \
  --filters Name=vpc-id,Values="$VPC_ID" Name=default-for-az,Values=true \
  --query 'sort_by(Subnets, &AvailabilityZone)[].[SubnetId,AvailabilityZone]' \
  --output text)

if [[ "${#SUBNET_ROWS[@]}" -lt 2 ]]; then
  echo "At least 2 public subnets in separate AZs are required for ALB and ASG."
  exit 1
fi

SUBNET_IDS=()
SUBNET_AZS=()
for row in "${SUBNET_ROWS[@]}"; do
  s_id="$(echo "$row" | awk '{print $1}')"
  s_az="$(echo "$row" | awk '{print $2}')"
  SUBNET_IDS+=("$s_id")
  SUBNET_AZS+=("$s_az")
done

DB_SUBNET_ID="${SUBNET_IDS[0]}"
DB_AZ="${SUBNET_AZS[0]}"
ASG_SUBNETS_CSV="$(IFS=,; echo "${SUBNET_IDS[*]}")"

echo "VPC=${VPC_ID} (${VPC_CIDR}), AMI=${AMI_ID}, DB_AZ=${DB_AZ} (${DB_SUBNET_ID})"

echo "[7/11] Provisioning least-privilege Security Groups (alb-sg -> app-sg -> db-sg)..."
ensure_sg() {
  local sg_name="$1"
  local sg_desc="$2"
  local existing
  existing="$(aws_cmd ec2 describe-security-groups \
    --filters Name=vpc-id,Values="$VPC_ID" Name=group-name,Values="$sg_name" \
    --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)"
  if [[ -n "$existing" && "$existing" != "None" ]]; then
    echo "$existing"
  else
    aws_cmd ec2 create-security-group \
      --group-name "$sg_name" \
      --description "$sg_desc" \
      --vpc-id "$VPC_ID" \
      --tag-specifications "ResourceType=security-group,Tags=[{Key=Name,Value=${sg_name}},{Key=Project,Value=${PROJECT_TAG}}]" \
      --query 'GroupId' --output text
  fi
}

ALB_SG_ID="$(ensure_sg "stratapulse-alb-sg" "StrataPulse ALB HTTP ingress")"
APP_SG_ID="$(ensure_sg "stratapulse-app-sg" "StrataPulse App nodes ingress from ALB only")"
DB_SG_ID="$(ensure_sg "stratapulse-db-sg" "StrataPulse PostgreSQL ingress from App nodes only")"

aws_cmd ec2 authorize-security-group-ingress --group-id "$ALB_SG_ID" --protocol tcp --port 80 --cidr 0.0.0.0/0 >/dev/null 2>&1 || true
aws_cmd ec2 authorize-security-group-ingress --group-id "$APP_SG_ID" --protocol tcp --port 8000 --source-group "$ALB_SG_ID" >/dev/null 2>&1 || true
aws_cmd ec2 authorize-security-group-ingress --group-id "$DB_SG_ID" --protocol tcp --port 5432 --source-group "$APP_SG_ID" >/dev/null 2>&1 || true

echo "Security Groups: ALB=${ALB_SG_ID}, APP=${APP_SG_ID}, DB=${DB_SG_ID}"

echo "[8/11] Provisioning 10 GB encrypted gp3 EBS volume (DeleteOnTermination=false) and Stateful DB EC2..."
EBS_VOLUME_ID="$(aws_cmd ec2 describe-volumes \
  --filters Name=tag:Name,Values=stratapulse-db-ebs Name=availability-zone,Values="$DB_AZ" Name=status,Values=available,in-use \
  --query 'Volumes[0].VolumeId' --output text 2>/dev/null || true)"

if [[ -z "$EBS_VOLUME_ID" || "$EBS_VOLUME_ID" == "None" ]]; then
  EBS_VOLUME_ID="$(aws_cmd ec2 create-volume \
    --availability-zone "$DB_AZ" \
    --size 10 \
    --volume-type gp3 \
    --encrypted \
    --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=stratapulse-db-ebs},{Key=Project,Value=${PROJECT_TAG}},{Key=Backup,Value=True}]" \
    --query 'VolumeId' --output text)"
  aws_cmd ec2 wait volume-available --volume-ids "$EBS_VOLUME_ID"
fi
echo "Secondary EBS Volume: ${EBS_VOLUME_ID} (${DB_AZ}, 10 GB gp3 encrypted)"

render_userdata_plain "${SCRIPT_DIR}/01-db-ebs-setup.sh" \
  "__AWS_REGION__" "$AWS_REGION" \
  "__VPC_CIDR__" "$VPC_CIDR" \
  "__DB_NAME__" "$DB_NAME" \
  "__DB_USER__" "$DB_USER" \
  "__DB_PASSWORD_PARAM__" "$DB_PASSWORD_PARAM" > "$TMP_DB_USERDATA"

DB_INSTANCE_ID="$(aws_cmd ec2 describe-instances \
  --filters Name=tag:Name,Values=stratapulse-db-ec2 Name=instance-state-name,Values=pending,running \
  --query 'Reservations[0].Instances[0].InstanceId' --output text 2>/dev/null || true)"

if [[ -z "$DB_INSTANCE_ID" || "$DB_INSTANCE_ID" == "None" ]]; then
  KEY_ARGS=()
  if [[ -n "$KEY_PAIR_NAME" ]]; then
    KEY_ARGS+=(--key-name "$KEY_PAIR_NAME")
  fi

  DB_INSTANCE_ID="$(cd "$REPO_ROOT" && aws_cmd ec2 run-instances \
    --image-id "$AMI_ID" \
    --instance-type t3.micro \
    --credit-specification CpuCredits=standard \
    --subnet-id "$DB_SUBNET_ID" \
    --security-group-ids "$DB_SG_ID" \
    --iam-instance-profile "Name=${DB_PROFILE_NAME}" \
    --metadata-options "HttpEndpoint=enabled,HttpTokens=required,HttpPutResponseHopLimit=1" \
    --block-device-mappings '[{"DeviceName":"/dev/xvda","Ebs":{"VolumeType":"gp3","Encrypted":true,"DeleteOnTermination":true}}]' \
    --user-data "file://infra/.db-userdata.tmp.sh" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=stratapulse-db-ec2},{Key=Project,Value=${PROJECT_TAG}}]" \
    "${KEY_ARGS[@]}" \
    --query 'Instances[0].InstanceId' --output text)"
fi
rm -f "$TMP_DB_USERDATA"

echo "Waiting for Stateful DB EC2 (${DB_INSTANCE_ID}) to enter running state..."
aws_cmd ec2 wait instance-running --instance-ids "$DB_INSTANCE_ID"

DB_PRIVATE_IP="$(aws_cmd ec2 describe-instances \
  --instance-ids "$DB_INSTANCE_ID" \
  --query 'Reservations[0].Instances[0].PrivateIpAddress' --output text)"
echo "Stateful DB EC2 Running: ${DB_INSTANCE_ID} (${DB_PRIVATE_IP})"

VOL_ATTACHED_TO="$(aws_cmd ec2 describe-volumes --volume-ids "$EBS_VOLUME_ID" --query 'Volumes[0].Attachments[0].InstanceId' --output text 2>/dev/null || true)"
if [[ "$VOL_ATTACHED_TO" != "$DB_INSTANCE_ID" ]]; then
  aws_cmd ec2 attach-volume \
    --volume-id "$EBS_VOLUME_ID" \
    --instance-id "$DB_INSTANCE_ID" \
    --device /dev/sdf >/dev/null
  aws_cmd ec2 wait volume-in-use --volume-ids "$EBS_VOLUME_ID"
fi

aws_cmd ec2 modify-instance-attribute \
  --instance-id "$DB_INSTANCE_ID" \
  --block-device-mappings '[{"DeviceName":"/dev/sdf","Ebs":{"DeleteOnTermination":false}}]'

DLM_POLICY_ID=""
DLM_ROLE_NAME="stratapulse-dlm-role"
DLM_TRUST='{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"dlm.amazonaws.com"},"Action":"sts:AssumeRole"}]}'
if ! aws_cmd iam get-role --role-name "$DLM_ROLE_NAME" >/dev/null 2>&1; then
  aws_cmd iam create-role --role-name "$DLM_ROLE_NAME" --assume-role-policy-document "$DLM_TRUST" >/dev/null 2>&1 || true
  aws_cmd iam attach-role-policy --role-name "$DLM_ROLE_NAME" --policy-arn "arn:aws:iam::aws:policy/service-role/AWSDataLifecycleManagerServiceRole" >/dev/null 2>&1 || true
  sleep 5
fi
DLM_ROLE_ARN="$(aws_cmd iam get-role --role-name "$DLM_ROLE_NAME" --query 'Role.Arn' --output text 2>/dev/null || true)"
if [[ -n "$DLM_ROLE_ARN" && "$DLM_ROLE_ARN" != "None" ]]; then
  EXISTING_DLM="$(aws_cmd dlm get-lifecycle-policies --state ENABLED --query "Policies[?Description=='StrataPulse Daily EBS Snapshot Policy'].PolicyId | [0]" --output text 2>/dev/null || true)"
  if [[ -n "$EXISTING_DLM" && "$EXISTING_DLM" != "None" ]]; then
    DLM_POLICY_ID="$EXISTING_DLM"
  else
    DLM_POLICY_ID="$(aws_cmd dlm create-lifecycle-policy \
      --execution-role-arn "$DLM_ROLE_ARN" \
      --description "StrataPulse Daily EBS Snapshot Policy" \
      --state ENABLED \
      --policy-details '{"PolicyType":"EBS_SNAPSHOT_MANAGEMENT","ResourceTypes":["VOLUME"],"TargetTags":[{"Key":"Backup","Value":"True"}],"Schedules":[{"Name":"DailySnapshots","CreateRule":{"Interval":24,"IntervalUnit":"HOURS","Times":["03:00"]},"RetainRule":{"Count":3},"CopyTags":true}]}' \
      --query 'PolicyId' --output text 2>/dev/null || true)"
  fi
fi

echo "[9/11] Creating Launch Template (IMDSv2 HopLimit=2, ECR Instance Profile)..."
APP_USERDATA_B64="$(render_userdata_b64 "${SCRIPT_DIR}/02-app-userdata.sh" \
  "__AWS_REGION__" "$AWS_REGION" \
  "__ECR_REGISTRY__" "$ECR_REGISTRY" \
  "__ECR_IMAGE_URI__" "$ECR_IMAGE_URI" \
  "__DB_PRIVATE_IP__" "$DB_PRIVATE_IP" \
  "__DB_USER__" "$DB_USER" \
  "__DB_NAME__" "$DB_NAME" \
  "__DB_PASSWORD_PARAM__" "$DB_PASSWORD_PARAM")"

LT_NAME="stratapulse-app-lt"
KEY_JSON=""
if [[ -n "$KEY_PAIR_NAME" ]]; then
  KEY_JSON="\"KeyName\":\"${KEY_PAIR_NAME}\","
fi

LT_DATA="{${KEY_JSON}\"ImageId\":\"${AMI_ID}\",\"InstanceType\":\"t3.micro\",\"CreditSpecification\":{\"CpuCredits\":\"unlimited\"},\"Monitoring\":{\"Enabled\":true},\"IamInstanceProfile\":{\"Name\":\"${APP_PROFILE_NAME}\"},\"SecurityGroupIds\":[\"${APP_SG_ID}\"],\"MetadataOptions\":{\"HttpEndpoint\":\"enabled\",\"HttpTokens\":\"required\",\"HttpPutResponseHopLimit\":2},\"BlockDeviceMappings\":[{\"DeviceName\":\"/dev/xvda\",\"Ebs\":{\"VolumeType\":\"gp3\",\"Encrypted\":true,\"DeleteOnTermination\":true}}],\"UserData\":\"${APP_USERDATA_B64}\",\"TagSpecifications\":[{\"ResourceType\":\"instance\",\"Tags\":[{\"Key\":\"Name\",\"Value\":\"stratapulse-app-node\"},{\"Key\":\"Project\",\"Value\":\"${PROJECT_TAG}\"}]}]}"

LT_CHANGED=0
if aws_cmd ec2 describe-launch-templates --launch-template-names "$LT_NAME" >/dev/null 2>&1; then
  LT_ID="$(aws_cmd ec2 describe-launch-templates --launch-template-names "$LT_NAME" --query 'LaunchTemplates[0].LaunchTemplateId' --output text)"
  LATEST_VER="$(aws_cmd ec2 describe-launch-templates --launch-template-names "$LT_NAME" --query 'LaunchTemplates[0].LatestVersionNumber' --output text)"
  LATEST_DESC="$(aws_cmd ec2 describe-launch-template-versions --launch-template-id "$LT_ID" --versions "$LATEST_VER" --query 'LaunchTemplateVersions[0].VersionDescription' --output text 2>/dev/null || true)"
  if [[ "$LATEST_DESC" == "$IMAGE_TAG" ]]; then
    LT_VERSION="$LATEST_VER"
  else
    LT_VERSION="$(aws_cmd ec2 create-launch-template-version \
      --launch-template-name "$LT_NAME" \
      --version-description "$IMAGE_TAG" \
      --launch-template-data "$LT_DATA" \
      --query 'LaunchTemplateVersion.VersionNumber' --output text)"
    LT_CHANGED=1
  fi
else
  LT_ID="$(aws_cmd ec2 create-launch-template \
    --launch-template-name "$LT_NAME" \
    --version-description "$IMAGE_TAG" \
    --launch-template-data "$LT_DATA" \
    --tag-specifications "ResourceType=launch-template,Tags=[{Key=Project,Value=${PROJECT_TAG}}]" \
    --query 'LaunchTemplate.LaunchTemplateId' --output text)"
  LT_VERSION="1"
  LT_CHANGED=1
fi
echo "Launch Template: ${LT_ID} (v${LT_VERSION})"

echo "[10/11] Creating Target Group, Internet-facing ALB, and Auto Scaling Group..."
TG_NAME="stratapulse-tg"
TG_ARN="$(aws_cmd elbv2 describe-target-groups --names "$TG_NAME" --query 'TargetGroups[0].TargetGroupArn' --output text 2>/dev/null || true)"
if [[ -z "$TG_ARN" || "$TG_ARN" == "None" ]]; then
  TG_ARN="$(aws_cmd elbv2 create-target-group \
    --name "$TG_NAME" \
    --protocol HTTP \
    --port 8000 \
    --target-type instance \
    --vpc-id "$VPC_ID" \
    --health-check-protocol HTTP \
    --health-check-path "/api/health" \
    --health-check-interval-seconds 15 \
    --health-check-timeout-seconds 5 \
    --healthy-threshold-count 2 \
    --unhealthy-threshold-count 3 \
    --matcher HttpCode=200 \
    --tags Key=Project,Value="$PROJECT_TAG" \
    --query 'TargetGroups[0].TargetGroupArn' --output text)"
  aws_cmd elbv2 modify-target-group-attributes \
    --target-group-arn "$TG_ARN" \
    --attributes Key=deregistration_delay.timeout_seconds,Value=30 >/dev/null
fi

ALB_NAME="stratapulse-alb"
ALB_ARN="$(aws_cmd elbv2 describe-load-balancers --names "$ALB_NAME" --query 'LoadBalancers[0].LoadBalancerArn' --output text 2>/dev/null || true)"
if [[ -z "$ALB_ARN" || "$ALB_ARN" == "None" ]]; then
  ALB_ARN="$(aws_cmd elbv2 create-load-balancer \
    --name "$ALB_NAME" \
    --scheme internet-facing \
    --type application \
    --subnets "${SUBNET_IDS[@]}" \
    --security-groups "$ALB_SG_ID" \
    --tags Key=Project,Value="$PROJECT_TAG" \
    --query 'LoadBalancers[0].LoadBalancerArn' --output text)"
fi

ALB_DNS="$(aws_cmd elbv2 describe-load-balancers --load-balancer-arns "$ALB_ARN" --query 'LoadBalancers[0].DNSName' --output text)"
ALB_URL="http://${ALB_DNS}"

LISTENER_ARN="$(aws_cmd elbv2 describe-listeners --load-balancer-arn "$ALB_ARN" --query 'Listeners[?Port==`80`].ListenerArn | [0]' --output text 2>/dev/null || true)"
if [[ -z "$LISTENER_ARN" || "$LISTENER_ARN" == "None" ]]; then
  LISTENER_ARN="$(aws_cmd elbv2 create-listener \
    --load-balancer-arn "$ALB_ARN" \
    --protocol HTTP \
    --port 80 \
    --default-actions Type=forward,TargetGroupArn="$TG_ARN" \
    --query 'Listeners[0].ListenerArn' --output text)"
fi

ASG_NAME="stratapulse-asg"
EXISTING_ASG="$(aws_cmd autoscaling describe-auto-scaling-groups --auto-scaling-group-names "$ASG_NAME" --query 'AutoScalingGroups[0].AutoScalingGroupName' --output text 2>/dev/null || true)"
if [[ -z "$EXISTING_ASG" || "$EXISTING_ASG" == "None" ]]; then
  aws_cmd autoscaling create-auto-scaling-group \
    --auto-scaling-group-name "$ASG_NAME" \
    --launch-template "LaunchTemplateId=${LT_ID},Version=${LT_VERSION}" \
    --min-size 1 \
    --desired-capacity 1 \
    --max-size 3 \
    --default-instance-warmup 180 \
    --health-check-type ELB \
    --health-check-grace-period 480 \
    --vpc-zone-identifier "$ASG_SUBNETS_CSV" \
    --target-group-arns "$TG_ARN" \
    --tags "Key=Project,Value=${PROJECT_TAG},PropagateAtLaunch=true"
else
  aws_cmd autoscaling update-auto-scaling-group \
    --auto-scaling-group-name "$ASG_NAME" \
    --launch-template "LaunchTemplateId=${LT_ID},Version=${LT_VERSION}" \
    --min-size 1 \
    --desired-capacity 1 \
    --max-size 3 \
    --health-check-type ELB \
    --health-check-grace-period 480
  if [[ "$LT_CHANGED" == "1" ]]; then
    aws_cmd autoscaling start-instance-refresh \
      --auto-scaling-group-name "$ASG_NAME" \
      --preferences '{"MinHealthyPercentage":50,"InstanceWarmup":180}' >/dev/null 2>&1 || true
  fi
fi

POLICY_OK=0
for attempt in $(seq 1 12); do
  if aws_cmd autoscaling put-scaling-policy \
    --auto-scaling-group-name "$ASG_NAME" \
    --policy-name "stratapulse-cpu-50" \
    --policy-type TargetTrackingScaling \
    --target-tracking-configuration '{"PredefinedMetricSpecification":{"PredefinedMetricType":"ASGAverageCPUUtilization"},"TargetValue":50.0}' >/dev/null 2>&1; then
    POLICY_OK=1
    break
  fi
  echo "  Waiting for Auto Scaling Service-Linked Role propagation (${attempt}/12)..."
  sleep 5
done
if [[ "$POLICY_OK" -ne 1 ]]; then
  aws_cmd autoscaling put-scaling-policy \
    --auto-scaling-group-name "$ASG_NAME" \
    --policy-name "stratapulse-cpu-50" \
    --policy-type TargetTrackingScaling \
    --target-tracking-configuration '{"PredefinedMetricSpecification":{"PredefinedMetricType":"ASGAverageCPUUtilization"},"TargetValue":50.0}' >/dev/null
fi

(
  umask 077
  cat <<EOF > "${SCRIPT_DIR}/.deployed-resources.env"
AWS_PROFILE=${AWS_PROFILE}
AWS_REGION=${AWS_REGION}
ACCOUNT_ID=${ACCOUNT_ID}
VPC_ID=${VPC_ID}
VPC_CIDR=${VPC_CIDR}
AMI_ID=${AMI_ID}
ECR_REPO=${ECR_REPO}
ECR_IMAGE_URI=${ECR_IMAGE_URI}
DB_NAME=${DB_NAME}
DB_USER=${DB_USER}
DB_PASSWORD_PARAM=${DB_PASSWORD_PARAM}
APP_ROLE_NAME=${APP_ROLE_NAME}
APP_PROFILE_NAME=${APP_PROFILE_NAME}
DB_ROLE_NAME=${DB_ROLE_NAME}
DB_PROFILE_NAME=${DB_PROFILE_NAME}
DLM_ROLE_NAME=${DLM_ROLE_NAME}
DLM_POLICY_ID=${DLM_POLICY_ID}
ALB_SG_ID=${ALB_SG_ID}
APP_SG_ID=${APP_SG_ID}
DB_SG_ID=${DB_SG_ID}
DB_SUBNET_ID=${DB_SUBNET_ID}
DB_AZ=${DB_AZ}
DB_INSTANCE_ID=${DB_INSTANCE_ID}
DB_PRIVATE_IP=${DB_PRIVATE_IP}
EBS_VOLUME_ID=${EBS_VOLUME_ID}
LT_NAME=${LT_NAME}
LT_ID=${LT_ID}
LT_VERSION=${LT_VERSION}
TG_ARN=${TG_ARN}
ALB_ARN=${ALB_ARN}
LISTENER_ARN=${LISTENER_ARN}
ALB_DNS=${ALB_DNS}
ALB_URL=${ALB_URL}
ASG_NAME=${ASG_NAME}
KEY_PAIR_NAME=${KEY_PAIR_NAME}
EOF
)

echo "[11/11] Waiting for ALB active state and healthy /api/health target..."
aws_cmd elbv2 wait load-balancer-available --load-balancer-arns "$ALB_ARN"

HEALTHY=0
for attempt in $(seq 1 40); do
  TARGET_STATES="$(aws_cmd elbv2 describe-target-health --target-group-arn "$TG_ARN" --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State,TargetHealth.Reason]' --output text 2>/dev/null || true)"
  echo "  [Attempt ${attempt}/40] Targets: ${TARGET_STATES:-registering...}"
  if echo "$TARGET_STATES" | grep -Eq '(^|[[:space:]])healthy([[:space:]]|$)'; then
    HTTP_CODE="$(curl -s --max-time 5 -w '\n%{http_code}' "${ALB_URL}/api/health" 2>/dev/null | tail -n 1 | tr -d '\r' || echo "000")"
    if [[ "$HTTP_CODE" == "200" ]]; then
      HEALTHY=1
      break
    fi
  fi
  sleep 15
done

if [[ "$HEALTHY" -ne 1 ]]; then
  echo "Timed out waiting for ALB /api/health to return HTTP 200."
  exit 1
fi

echo ""
echo "================================================================"
echo "StrataPulse Live Deployment Verified!"
echo "Live ALB URL : ${ALB_URL}"
echo "Health Check : ${ALB_URL}/api/health (HTTP 200)"
echo "State File   : ${SCRIPT_DIR}/.deployed-resources.env"
echo "Teardown Cmd : bash infra/04-teardown-aws.sh"
echo "================================================================"
