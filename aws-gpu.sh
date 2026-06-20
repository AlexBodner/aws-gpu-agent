#!/usr/bin/env bash
# aws-gpu - create and drive an AWS EC2 GPU instance for AI workloads.
#
# A dependency-light wrapper around the AWS CLI plus SSH/SCP. It launches a
# Deep Learning AMI GPU instance, uploads code, runs long jobs in tmux, streams
# logs, downloads results, and handles start/stop/terminate lifecycle commands.
set -euo pipefail

VERSION="0.1.0"

NAME="${NAME:-aws-gpu}"
REGION="${REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}}"
INSTANCE_TYPE="${INSTANCE_TYPE:-g5.xlarge}"
AMI_ID="${AMI_ID:-}"
AMI_SSM_PARAMETER="${AMI_SSM_PARAMETER:-/aws/service/deeplearning/ami/x86_64/oss-nvidia-driver-gpu-pytorch-2.10-ubuntu-24.04/latest/ami-id}"
KEY_NAME="${KEY_NAME:-aws-gpu-agent}"
KEY_FILE="${KEY_FILE:-$HOME/.ssh/${KEY_NAME}.pem}"
SECURITY_GROUP_NAME="${SECURITY_GROUP_NAME:-aws-gpu-agent-ssh}"
VOLUME_SIZE="${VOLUME_SIZE:-200}"
SSH_USER="${SSH_USER:-ubuntu}"
SPOT="${SPOT:-0}"
PROFILE_ARG=()
[[ -n "${AWS_PROFILE:-}" ]] && PROFILE_ARG=(--profile "$AWS_PROFILE")

SELF="$(basename "$0")"

die() { echo "error: $*" >&2; exit 1; }

require_aws() {
  command -v aws >/dev/null 2>&1 || die "aws CLI not found. Install it, then run: aws configure or aws sso login"
  aws "${PROFILE_ARG[@]}" sts get-caller-identity --region "$REGION" >/dev/null \
    || die "AWS credentials are not active. Run: aws configure, or aws sso login"
}

require_ssh_tools() {
  command -v ssh >/dev/null 2>&1 || die "ssh not found"
  command -v scp >/dev/null 2>&1 || die "scp not found"
}

instance_id() {
  aws "${PROFILE_ARG[@]}" ec2 describe-instances --region "$REGION" \
    --filters "Name=tag:Name,Values=${NAME}" "Name=instance-state-name,Values=pending,running,stopping,stopped" \
    --query 'Reservations[].Instances[] | sort_by(@, &LaunchTime)[-1].InstanceId' \
    --output text | sed '/^None$/d'
}

public_dns() {
  local id="${1:-$(instance_id)}"
  [[ -n "$id" ]] || die "No instance named ${NAME} found"
  aws "${PROFILE_ARG[@]}" ec2 describe-instances --region "$REGION" --instance-ids "$id" \
    --query 'Reservations[0].Instances[0].PublicDnsName' --output text
}

resolve_ami() {
  if [[ -n "$AMI_ID" ]]; then
    echo "$AMI_ID"
    return
  fi
  aws "${PROFILE_ARG[@]}" ssm get-parameter --region "$REGION" \
    --name "$AMI_SSM_PARAMETER" --query 'Parameter.Value' --output text
}

root_device_name() {
  local ami="$1"
  aws "${PROFILE_ARG[@]}" ec2 describe-images --region "$REGION" --image-ids "$ami" \
    --query 'Images[0].RootDeviceName' --output text
}

ensure_key_pair() {
  mkdir -p "$(dirname "$KEY_FILE")"
  if aws "${PROFILE_ARG[@]}" ec2 describe-key-pairs --region "$REGION" --key-names "$KEY_NAME" >/dev/null 2>&1; then
    [[ -f "$KEY_FILE" ]] || die "EC2 key pair ${KEY_NAME} exists, but ${KEY_FILE} is missing. Set KEY_FILE to the private key path."
    chmod 600 "$KEY_FILE"
    return
  fi
  echo "Creating EC2 key pair ${KEY_NAME} at ${KEY_FILE}"
  aws "${PROFILE_ARG[@]}" ec2 create-key-pair --region "$REGION" --key-name "$KEY_NAME" \
    --query 'KeyMaterial' --output text > "$KEY_FILE"
  chmod 600 "$KEY_FILE"
}

default_vpc_id() {
  aws "${PROFILE_ARG[@]}" ec2 describe-vpcs --region "$REGION" \
    --filters Name=isDefault,Values=true --query 'Vpcs[0].VpcId' --output text
}

ensure_security_group() {
  local vpc sg my_ip
  vpc="$(default_vpc_id)"
  [[ -n "$vpc" && "$vpc" != "None" ]] || die "No default VPC found. Create one or extend the script with SUBNET_ID/SECURITY_GROUP_ID support."

  sg="$(aws "${PROFILE_ARG[@]}" ec2 describe-security-groups --region "$REGION" \
    --filters "Name=group-name,Values=${SECURITY_GROUP_NAME}" "Name=vpc-id,Values=${vpc}" \
    --query 'SecurityGroups[0].GroupId' --output text 2>/dev/null || true)"

  if [[ -z "$sg" || "$sg" == "None" ]]; then
    sg="$(aws "${PROFILE_ARG[@]}" ec2 create-security-group --region "$REGION" \
      --group-name "$SECURITY_GROUP_NAME" \
      --description "SSH access for aws-gpu-agent" \
      --vpc-id "$vpc" --query 'GroupId' --output text)"
  fi

  my_ip="$(curl -fsSL https://checkip.amazonaws.com || true)"
  [[ -n "$my_ip" ]] || die "Could not detect current public IP for SSH security group rule"
  aws "${PROFILE_ARG[@]}" ec2 authorize-security-group-ingress --region "$REGION" \
    --group-id "$sg" --protocol tcp --port 22 --cidr "${my_ip}/32" >/dev/null 2>&1 || true
  echo "$sg"
}

ssh_base() {
  local host
  host="$(public_dns)"
  [[ -n "$host" && "$host" != "None" ]] || die "Instance has no public DNS yet"
  ssh -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new -o ServerAliveInterval=30 "${SSH_USER}@${host}" "$@"
}

remote() { ssh_base "$1"; }

cmd_create() {
  require_ssh_tools
  ensure_key_pair
  local ami root_device sg id market_args=()
  ami="$(resolve_ami)"
  root_device="$(root_device_name "$ami")"
  sg="$(ensure_security_group)"
  [[ "$SPOT" == "1" ]] && market_args=(--instance-market-options 'MarketType=spot,SpotOptions={InstanceInterruptionBehavior=stop}')

  echo "Creating ${NAME}: ${INSTANCE_TYPE}, AMI ${ami}, ${VOLUME_SIZE}GB, region ${REGION}"
  id="$(aws "${PROFILE_ARG[@]}" ec2 run-instances --region "$REGION" \
    --image-id "$ami" \
    --instance-type "$INSTANCE_TYPE" \
    --key-name "$KEY_NAME" \
    --security-group-ids "$sg" \
    --block-device-mappings "DeviceName=${root_device},Ebs={VolumeSize=${VOLUME_SIZE},VolumeType=gp3,DeleteOnTermination=true}" \
    --tag-specifications "ResourceType=instance,Tags=[{Key=Name,Value=${NAME}}]" \
    "${market_args[@]}" \
    --query 'Instances[0].InstanceId' --output text)"

  echo "Created ${id}. Waiting for running state..."
  aws "${PROFILE_ARG[@]}" ec2 wait instance-running --region "$REGION" --instance-ids "$id"
  echo "Instance is running. SSH may need another minute while cloud-init finishes."
  echo "Next: ${SELF} status"
  echo "Billing runs while the instance is running. Use '${SELF} stop' when idle or '${SELF} delete' when done."
}

cmd_push() {
  require_ssh_tools
  local src="${1:-.}" dest="${2:-$(basename "$(cd "${1:-.}" && pwd)")}" tar="/tmp/aws_gpu_push_$$.tar.gz" host
  if git -C "$src" rev-parse --git-dir >/dev/null 2>&1; then
    echo "Packing committed files from ${src}"
    (cd "$src" && git archive --format=tar.gz -o "$tar" HEAD)
  else
    echo "Packing ${src}"
    tar czf "$tar" -C "$(dirname "$src")" "$(basename "$src")"
  fi
  host="$(public_dns)"
  scp -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new "$tar" "${SSH_USER}@${host}:~/_push.tar.gz"
  remote "set -e; rm -rf '${dest}' && mkdir -p '${dest}' && tar xzf _push.tar.gz -C '${dest}' && rm _push.tar.gz"
  rm -f "$tar"
  echo "Uploaded to ~/${dest}"
}

cmd_ssh() { remote "$1"; }
cmd_shell() { ssh_base; }

cmd_run() {
  local cmd="$1" session="${2:-job}"
  remote "tmux new-session -d -s '${session}' '${cmd} 2>&1 | tee ~/${session}.log'"
  echo "Running in tmux session '${session}'. Logs: ${SELF} logs ${session}.log"
}

cmd_wait() {
  local session="${1:-job}"
  remote "while tmux has-session -t '${session}' 2>/dev/null; do sleep 10; done; echo SESSION_DONE; tail -n 40 ~/${session}.log 2>/dev/null"
}

cmd_logs() { remote "tail -n 40 -f '${1:?usage: logs <remote-file>}'"; }
cmd_status() { remote "tmux ls 2>/dev/null || echo '(no tmux sessions)'; echo ---; nvidia-smi || true; echo ---; cloud-init status --long 2>/dev/null || true"; }
cmd_pull() {
  require_ssh_tools
  local host
  host="$(public_dns)"
  scp -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new -r "${SSH_USER}@${host}:~/${1:?usage: pull <remote> [local]}" "${2:-.}"
}
cmd_put() {
  require_ssh_tools
  local host
  host="$(public_dns)"
  scp -i "$KEY_FILE" -o StrictHostKeyChecking=accept-new -r "${1:?usage: put <local> <remote>}" "${SSH_USER}@${host}:~/${2:?}"
}
cmd_list() {
  aws "${PROFILE_ARG[@]}" ec2 describe-instances --region "$REGION" \
    --filters 'Name=instance-state-name,Values=pending,running,stopping,stopped' \
    --query 'Reservations[].Instances[].{Name:Tags[?Key==`Name`]|[0].Value,Id:InstanceId,Type:InstanceType,State:State.Name,PublicDns:PublicDnsName}' \
    --output table
}
cmd_start() {
  local id
  id="$(instance_id)"
  [[ -n "$id" ]] || die "No instance named ${NAME} found"
  aws "${PROFILE_ARG[@]}" ec2 start-instances --region "$REGION" --instance-ids "$id" >/dev/null
  aws "${PROFILE_ARG[@]}" ec2 wait instance-running --region "$REGION" --instance-ids "$id"
  echo "Started ${id}"
}
cmd_stop() {
  local id
  id="$(instance_id)"
  [[ -n "$id" ]] || die "No instance named ${NAME} found"
  aws "${PROFILE_ARG[@]}" ec2 stop-instances --region "$REGION" --instance-ids "$id" >/dev/null
  echo "Stopping ${id}; EBS disk is kept."
}
cmd_delete() {
  local id
  id="$(instance_id)"
  [[ -n "$id" ]] || die "No instance named ${NAME} found"
  aws "${PROFILE_ARG[@]}" ec2 terminate-instances --region "$REGION" --instance-ids "$id" >/dev/null
  echo "Terminating ${id}; root EBS volume will be deleted."
}

usage() {
  cat <<EOF
aws-gpu ${VERSION} - launch and drive AWS EC2 GPU instances.

Usage: ${SELF} <command> [args]

  create                      create an EC2 GPU instance
  push <dir> [dest]           upload a local repo/dir
  ssh "<cmd>"                 run one command on the instance
  shell                       open interactive SSH
  run "<cmd>" [session]       run a long job in tmux
  wait [session]              block until a tmux session ends
  logs <remote-file>          tail -f a remote log file
  status                      tmux sessions + nvidia-smi
  pull <remote> [local]       download files from the instance
  put <local> <remote>        upload files to the instance
  list                        list running/stopped instances
  start | stop | delete       lifecycle controls

Config env vars:
  NAME REGION AWS_PROFILE INSTANCE_TYPE AMI_ID AMI_SSM_PARAMETER
  KEY_NAME KEY_FILE SECURITY_GROUP_NAME VOLUME_SIZE SSH_USER SPOT

Example:
  NAME=llm INSTANCE_TYPE=g5.2xlarge REGION=us-east-1 ${SELF} create
EOF
}

ACTION="${1:-}"; shift || true
case "$ACTION" in
  create) require_aws; cmd_create ;;
  push) require_aws; cmd_push "$@" ;;
  ssh) require_aws; cmd_ssh "$@" ;;
  shell) require_aws; cmd_shell ;;
  run) require_aws; cmd_run "$@" ;;
  wait) require_aws; cmd_wait "$@" ;;
  logs) require_aws; cmd_logs "$@" ;;
  status) require_aws; cmd_status ;;
  pull) require_aws; cmd_pull "$@" ;;
  put) require_aws; cmd_put "$@" ;;
  list) require_aws; cmd_list ;;
  start) require_aws; cmd_start ;;
  stop) require_aws; cmd_stop ;;
  delete) require_aws; cmd_delete ;;
  version|--version|-v) echo "aws-gpu ${VERSION}" ;;
  help|--help|-h|"") usage ;;
  *) echo "Unknown command: ${ACTION}"; echo; usage; exit 1 ;;
esac
