#!/usr/bin/env bash
set -euo pipefail

umask 077
touch /var/log/stratapulse-app-userdata.log
chmod 600 /var/log/stratapulse-app-userdata.log
exec > >(tee /var/log/stratapulse-app-userdata.log) 2>&1

AWS_REGION="__AWS_REGION__"
ECR_REGISTRY="__ECR_REGISTRY__"
ECR_IMAGE_URI="__ECR_IMAGE_URI__"
DB_PRIVATE_IP="__DB_PRIVATE_IP__"
DB_USER="__DB_USER__"
DB_NAME="__DB_NAME__"
DB_PASSWORD_PARAM="__DB_PASSWORD_PARAM__"

dnf install -y docker
systemctl enable docker
systemctl start docker

for _ in $(seq 1 30); do
  if aws sts get-caller-identity --region "$AWS_REGION" >/dev/null 2>&1; then
    break
  fi
  sleep 3
done

DB_PASSWORD=""
for _ in $(seq 1 30); do
  if DB_PASSWORD="$(aws ssm get-parameter --region "$AWS_REGION" --name "$DB_PASSWORD_PARAM" --with-decryption --query 'Parameter.Value' --output text 2>/dev/null)" && [[ -n "$DB_PASSWORD" ]]; then
    break
  fi
  sleep 3
done

if [[ -z "$DB_PASSWORD" ]]; then
  echo "Failed to fetch database password from SSM Parameter Store."
  exit 1
fi

ENCODED_PASS="$(RAW_PW="$DB_PASSWORD" python3 -c 'import os, urllib.parse; print(urllib.parse.quote(os.environ["RAW_PW"], safe=""))')"
ENV_FILE="/run/stratapulse.env"
printf 'DATABASE_URL=postgresql://%s:%s@%s:5432/%s\n' "$DB_USER" "$ENCODED_PASS" "$DB_PRIVATE_IP" "$DB_NAME" > "$ENV_FILE"
chmod 600 "$ENV_FILE"
unset DB_PASSWORD ENCODED_PASS

for _ in $(seq 1 10); do
  if aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$ECR_REGISTRY"; then
    break
  fi
  sleep 5
done

docker pull "$ECR_IMAGE_URI"
docker rm -f stratapulse >/dev/null 2>&1 || true

docker run -d \
  --name stratapulse \
  --restart always \
  --cap-drop=ALL \
  --security-opt=no-new-privileges:true \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  --pids-limit=128 \
  --memory=512m \
  -p 8000:8000 \
  --env-file "$ENV_FILE" \
  "$ECR_IMAGE_URI"

rm -f "$ENV_FILE"
echo "StrataPulse application container started."
