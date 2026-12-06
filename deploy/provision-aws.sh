#!/usr/bin/env bash
# provision-aws.sh - creates the Linux VM FormFlow runs on (EC2), using the AWS CLI only.
# Creates: security group (80 + 22), key pair, Ubuntu 24.04 instance with Docker, Elastic IP.
# Usage:   export DOCKERHUB_USERNAME=yourname ; ./deploy/provision-aws.sh
# Options: REGION (eu-north-1)  INSTANCE_TYPE (t3.micro)  SSH_CIDR (0.0.0.0/0, see README)
# If anything fails part-way, everything this run created is removed automatically.
set -euo pipefail

# Git Bash on Windows rewrites any argument that starts with "/" into a Windows path
# (for example /dev/sda1 becomes C:/Program Files/Git/dev/sda1). Switch that off.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'
cd "$(dirname "$0")/.."

: "${DOCKERHUB_USERNAME:?export DOCKERHUB_USERNAME=labson20 first}"
REGION="${REGION:-eu-north-1}"
export AWS_DEFAULT_REGION="$REGION" AWS_REGION="$REGION"
NAME="${NAME:-formflow}"
INSTANCE_TYPE="${INSTANCE_TYPE:-t3.micro}"
SSH_CIDR="${SSH_CIDR:-0.0.0.0/0}"
KEY_NAME="$NAME-key"
KEY_FILE="$NAME-key.pem"
SG_ID=""; INSTANCE_ID=""; ALLOC_ID=""

say() { printf '\n==> %s\n' "$*"; }
[[ ! -f infra.env ]] || { echo "infra.env exists - already provisioned. Run deploy/teardown-aws.sh first."; exit 1; }

say "Checking AWS credentials (region: $REGION)"
aws sts get-caller-identity --query Arn --output text

say "Looking up the latest Ubuntu 24.04 AMI (done first, so a failure leaves nothing behind)"
AMI_ID="$(aws ssm get-parameter \
  --name /aws/service/canonical/ubuntu/server/24.04/stable/current/amd64/hvm/ebs-gp3/ami-id \
  --query Parameter.Value --output text 2>/dev/null || true)"
if [[ -z "$AMI_ID" || "$AMI_ID" == "None" ]]; then
  echo "  SSM lookup returned nothing, trying the EC2 image catalogue instead..."
  AMI_ID="$(aws ec2 describe-images --owners 099720109477 \
    --filters "Name=name,Values=ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*" "Name=state,Values=available" \
    --query "Images | sort_by(@, &CreationDate) | [-1].ImageId" --output text)"
fi
[[ -n "$AMI_ID" && "$AMI_ID" != "None" ]] || { echo "Could not find an Ubuntu 24.04 image in $REGION. Try another REGION."; exit 1; }
echo "  Using AMI: $AMI_ID"

say "Finding the default VPC and subnet"
VPC_ID="$(aws ec2 describe-vpcs --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text)"
[[ "$VPC_ID" != "None" ]] || { echo "No default VPC in $REGION. Create one: aws ec2 create-default-vpc"; exit 1; }
SUBNET_ID="$(aws ec2 describe-subnets --filters "Name=vpc-id,Values=$VPC_ID" Name=default-for-az,Values=true \
  --query 'Subnets[0].SubnetId' --output text)"

# From here on we create things. If any later step fails, remove whatever exists so a re-run starts clean.
cleanup_on_error() {
  trap - ERR
  echo; echo "!! Provisioning failed - removing the partial resources this run created..." >&2
  if [[ -n "$INSTANCE_ID" ]]; then
    aws ec2 terminate-instances --instance-ids "$INSTANCE_ID" >/dev/null 2>&1 || true
    aws ec2 wait instance-terminated --instance-ids "$INSTANCE_ID" 2>/dev/null || true
  fi
  [[ -z "$ALLOC_ID" ]] || aws ec2 release-address --allocation-id "$ALLOC_ID" >/dev/null 2>&1 || true
  if [[ -n "$SG_ID" ]]; then
    for _ in $(seq 1 10); do aws ec2 delete-security-group --group-id "$SG_ID" >/dev/null 2>&1 && break; sleep 5; done
  fi
  aws ec2 delete-key-pair --key-name "$KEY_NAME" >/dev/null 2>&1 || true
  rm -f "$KEY_FILE"
  echo "!! Cleanup done. Fix the error shown above, then run the script again." >&2
}
trap cleanup_on_error ERR

say "Creating security group: only port 80 (public) and 22 (SSH key auth, used by the pipeline)"
SG_ID="$(aws ec2 create-security-group --group-name "$NAME-sg" --description "FormFlow web and ssh" \
  --vpc-id "$VPC_ID" --query GroupId --output text)"
aws ec2 authorize-security-group-ingress --group-id "$SG_ID" --ip-permissions \
  "IpProtocol=tcp,FromPort=80,ToPort=80,IpRanges=[{CidrIp=0.0.0.0/0,Description=public-web}]" \
  "IpProtocol=tcp,FromPort=22,ToPort=22,IpRanges=[{CidrIp=$SSH_CIDR,Description=ssh-deploy}]" >/dev/null

say "Creating SSH key pair -> $KEY_FILE (keep it private; it is git-ignored)"
aws ec2 create-key-pair --key-name "$KEY_NAME" --query KeyMaterial --output text > "$KEY_FILE"
sed -i 's/\r$//' "$KEY_FILE"   # strip any Windows line endings
chmod 400 "$KEY_FILE"

say "Preparing first-boot script (installs Docker, creates /opt/formflow/.env with a random DB password)"
USERDATA="$(cat <<'USERDATA_EOF'
#!/bin/bash
set -euxo pipefail
curl -fsSL https://get.docker.com | sh
usermod -aG docker ubuntu
mkdir -p /opt/formflow
cd /opt/formflow
umask 077
cat > .env <<ENV_EOF
DOCKERHUB_USERNAME=__DH__
IMAGE_TAG=none
POSTGRES_PASSWORD=$(openssl rand -hex 24)
ENV_EOF
chown -R ubuntu:ubuntu /opt/formflow
chmod 600 /opt/formflow/.env
USERDATA_EOF
)"
# Kept in a variable (not a temp file) so it works the same in WSL, Git Bash, Mac and Linux.
USERDATA="${USERDATA//__DH__/$DOCKERHUB_USERNAME}"

say "Launching the instance ($INSTANCE_TYPE)"
INSTANCE_ID="$(aws ec2 run-instances --image-id "$AMI_ID" --instance-type "$INSTANCE_TYPE" \
  --key-name "$KEY_NAME" --security-group-ids "$SG_ID" --subnet-id "$SUBNET_ID" \
  --user-data "$USERDATA" \
  --metadata-options HttpTokens=required,HttpEndpoint=enabled \
  --block-device-mappings 'DeviceName=/dev/sda1,Ebs={VolumeSize=20,VolumeType=gp3}' \
  --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=$NAME}]" \
  --query 'Instances[0].InstanceId' --output text)"
aws ec2 wait instance-running --instance-ids "$INSTANCE_ID"

say "Attaching an Elastic IP (so the public IP survives stop/start)"
ALLOC_ID="$(aws ec2 allocate-address --domain vpc --query AllocationId --output text)"
aws ec2 associate-address --instance-id "$INSTANCE_ID" --allocation-id "$ALLOC_ID" >/dev/null
IP="$(aws ec2 describe-addresses --allocation-ids "$ALLOC_ID" --query 'Addresses[0].PublicIp' --output text)"

cat > infra.env <<EOF
REGION=$REGION
NAME=$NAME
INSTANCE_ID=$INSTANCE_ID
SG_ID=$SG_ID
ALLOC_ID=$ALLOC_ID
KEY_NAME=$KEY_NAME
KEY_FILE=$KEY_FILE
PUBLIC_IP=$IP
EOF
trap - ERR

cat <<EOF

Done. VM public IP: $IP   (region: $REGION)
First boot installs Docker (about 2-3 minutes). Wait for it with:
  ssh -i $KEY_FILE -o StrictHostKeyChecking=accept-new ubuntu@$IP "cloud-init status --wait && docker --version"

Now add these GitHub repository secrets (Settings > Secrets and variables > Actions):
  DOCKERHUB_USERNAME = $DOCKERHUB_USERNAME
  DOCKERHUB_TOKEN    = <Docker Hub access token with Read & Write>
  EC2_HOST           = $IP
  EC2_USER           = ubuntu
  EC2_SSH_KEY        = <paste the full contents of $KEY_FILE>
EOF
