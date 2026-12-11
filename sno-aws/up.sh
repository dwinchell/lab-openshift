#!/usr/bin/env bash
# Spin up a Single Node OpenShift cluster on AWS. Usage: ./up.sh
set -euo pipefail

CONFIG=~/.sno-aws/install-config.yaml           # your filled-in copy of install-config.example.yaml
DIR=~/.sno-aws/cluster-$(date +%Y%m%d-%H%M)      # new folder per run; KEEP it until down.sh finishes

# Refuse to start a second cluster while the last one may still be running.
if [ -e ~/.sno-aws/current ]; then
  echo "A cluster may still be up: $(cat ~/.sno-aws/current). Run ./down.sh first." >&2
  exit 1
fi

aws sts get-caller-identity                       # shows which AWS account you are about to spend in
mkdir -p "$DIR"
cp "$CONFIG" "$DIR/install-config.yaml"           # the installer consumes (deletes) this copy
echo "$DIR" > ~/.sno-aws/current                  # down.sh reads this

# THE line that starts billing (about 40-50 minutes).
openshift-install create cluster --dir "$DIR" --log-level=info

echo "Up. export KUBECONFIG=$DIR/auth/kubeconfig"
echo "Started $(date). Remember: ./down.sh when done."
