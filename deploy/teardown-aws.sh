#!/usr/bin/env bash
# teardown-aws.sh - delete everything provision-aws.sh created (stops all AWS charges for it).
set -euo pipefail

# Git Bash on Windows rewrites any argument that starts with "/" into a Windows path
# (for example /dev/sda1 becomes C:/Program Files/Git/dev/sda1). Switch that off.
export MSYS_NO_PATHCONV=1
export MSYS2_ARG_CONV_EXCL='*'
cd "$(dirname "$0")/.."
[[ -f infra.env ]] || { echo "infra.env not found - nothing to tear down."; exit 1; }
source ./infra.env
export AWS_DEFAULT_REGION="$REGION" AWS_REGION="$REGION"

read -r -p "Terminate instance $INSTANCE_ID, release $PUBLIC_IP and delete ALL data on the VM? [y/N] " a
[[ "$a" =~ ^[Yy]$ ]] || { echo "Cancelled."; exit 0; }

echo "==> Terminating instance"
aws ec2 terminate-instances --instance-ids "$INSTANCE_ID" >/dev/null
aws ec2 wait instance-terminated --instance-ids "$INSTANCE_ID"

echo "==> Releasing Elastic IP"
aws ec2 release-address --allocation-id "$ALLOC_ID" || true

echo "==> Deleting security group"
for i in $(seq 1 10); do
  aws ec2 delete-security-group --group-id "$SG_ID" 2>/dev/null && break
  echo "  waiting for network interface cleanup ($i/10)..."; sleep 6
done

echo "==> Deleting key pair"
aws ec2 delete-key-pair --key-name "$KEY_NAME" || true

rm -f "$KEY_FILE" infra.env
echo "Teardown complete. Also remember to delete the GitHub secrets that pointed at this VM."
