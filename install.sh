#!/usr/bin/env bash
# Installer for aws-gpu. Downloads aws-gpu.sh to ~/.local/bin/aws-gpu.
set -euo pipefail

REPO="${AWS_GPU_REPO:-AlexBodner/aws-gpu-agent}"
BRANCH="${AWS_GPU_BRANCH:-main}"
BIN_DIR="${AWS_GPU_BIN_DIR:-$HOME/.local/bin}"
URL="https://raw.githubusercontent.com/${REPO}/${BRANCH}/aws-gpu.sh"

mkdir -p "$BIN_DIR"
echo "Downloading aws-gpu from ${URL}"
curl -fsSL "$URL" -o "${BIN_DIR}/aws-gpu"
chmod +x "${BIN_DIR}/aws-gpu"
echo "Installed to ${BIN_DIR}/aws-gpu"

case ":${PATH}:" in
  *":${BIN_DIR}:"*) ;;
  *) echo "${BIN_DIR} is not on your PATH. Add: export PATH=\"${BIN_DIR}:\$PATH\"" ;;
esac

echo
echo "Next:"
echo "  aws configure   # or: aws sso login"
echo "  aws-gpu help"
echo "  NAME=llm INSTANCE_TYPE=g5.xlarge aws-gpu create"
