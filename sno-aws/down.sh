#!/usr/bin/env bash
# Tear down the cluster that up.sh created, then check for leftovers. Usage: ./down.sh
set -euo pipefail

DIR=$(cat ~/.sno-aws/current)
INFRA_ID=$(jq -r .infraID "$DIR/metadata.json")   # read now: destroy deletes metadata.json when it finishes

# THE line that stops billing. It deletes everything tagged with this cluster's ID,
# using $DIR/metadata.json. Safe to re-run if it fails partway.
openshift-install destroy cluster --dir "$DIR" --log-level=info

bash "$(dirname "$0")/check-leftovers.sh" "$INFRA_ID"

rm ~/.sno-aws/current                              # lets up.sh run again; the folder itself is kept
echo "Destroyed $INFRA_ID. You can delete $DIR once check-leftovers shows nothing."
