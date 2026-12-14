#!/usr/bin/env bash
# Single Node OpenShift labs on AWS, each tagged with when it should be destroyed.
#
#   ./lab-ctl.sh up <duration>               install a cluster that expires <duration> from now (~45 min)
#   ./lab-ctl.sh check                       list labs and when each expires
#   ./lab-ctl.sh destroy-in <duration> [lab] set a lab to expire <duration> from now (later or sooner)
#   ./lab-ctl.sh destroy <lab>               tear one lab down
#   ./lab-ctl.sh destroy --expired           tear down every lab past its expiry (the cleanup run)
#
# <duration> is minutes or hours: 30m, 4h. [lab] can be left out when only one lab exists.
# Tags on every resource:
#   lab-app=lab-openshift  lab-id=<lab>  lab-created-at=<UTC time>  lab-destroy-after=<UTC time>
set -euo pipefail

APP=lab-openshift
export AWS_REGION=${AWS_REGION:-us-east-1}
CONFIG=${LAB_INSTALL_CONFIG:-$HOME/.sno-aws/install-config.yaml}  # your copy of install-config.example.yaml

die() { echo "$*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
need() { command -v "$1" >/dev/null || die "$1 isn't on your PATH."; }

# "30m" or "4h" -> the UTC time that far from now
expiry_from_now() {
  [[ "${1:-}" =~ ^([0-9]+)([mh])$ ]] || die "Give a duration like 30m or 4h."
  local n=${BASH_REMATCH[1]} unit=minutes
  [ "${BASH_REMATCH[2]}" = h ] && unit=hours
  date -u -d "+$n $unit" +%Y-%m-%dT%H:%M:%SZ
}

# Every resource tagged for this app, as the Tagging API's JSON.
# The Tagging API keeps listing a deleted VPC endpoint for many hours, which made a destroyed lab
# look alive. So VPC endpoints count only while EC2 still has them.
resources_json() {
  local json live
  json=$(aws resourcegroupstaggingapi get-resources --tag-filters "Key=lab-app,Values=$APP" --output json) || return
  live=$(aws ec2 describe-vpc-endpoints --filters "Name=tag:lab-app,Values=$APP" \
    --query 'VpcEndpoints[?State!=`deleted`].VpcEndpointId' --output json) || return
  jq --argjson live "$live" '.ResourceTagMappingList |= map(select(
      (.ResourceARN | test(":vpc-endpoint/") | not)
      or ((.ResourceARN | split("/") | last) as $id | $live | any(. == $id))))' <<<"$json"
}

# One line per lab: lab-id <tab> created-at <tab> destroy-after <tab> resource count.
# A lab's expiry is the one on its VPC. Resources the cluster makes later (volumes, load balancers)
# copy the tags it was installed with, so they can carry an old time after destroy-in.
# With no VPC (a failed install, or a teardown that got partway), the earliest time on any of its
# resources counts. AWS can keep listing deleted resources with their old tags, which destroy-in
# can't change, so the earliest time is the one destroy-in can always move sooner.
labs_tsv() {
  jq -r '[.ResourceTagMappingList[] | (.Tags | from_entries) as $t |
      {arn: .ResourceARN, lab: ($t["lab-id"] // "?"),
       created: ($t["lab-created-at"] // "?"), expires: ($t["lab-destroy-after"] // "?")}]
    | group_by(.lab)[]
    | ([.[] | select(.arn | test(":vpc/")) | .expires] | first) as $vpc
    | ([.[] | .expires | select(. != "?")] | min) as $earliest
    | [.[0].lab, ([.[] | .created | select(. != "?")] | min // "?"), ($vpc // $earliest // "?"), length]
    | @tsv'
}

# ARNs of one lab's resources
lab_arns() {
  jq -r --arg lab "$1" '.ResourceTagMappingList[]
    | select((.Tags | from_entries)["lab-id"] == $lab) | .ResourceARN'
}

# The lab named, or the only lab there is
pick_lab() {
  if [ -n "${1:-}" ]; then echo "$1"; return; fi
  local labs; labs=$(resources_json | labs_tsv | cut -f1)
  [ -n "$labs" ] || die "No labs found."
  [ "$(wc -l <<<"$labs")" -eq 1 ] || die "More than one lab; name one: $(echo $labs)"
  echo "$labs"
}

# AWS makes a default security group with every VPC, and nothing tags it. destroy has to clear
# its rules before it can delete the VPC, and the cleaner may only touch lab-tagged resources,
# so tag the lab VPC's default group too. A failed install with no VPC has nothing to tag.
tag_default_sg() {
  local lab=$1 created=$2 expires=$3 vpc sg
  vpc=$(aws ec2 describe-vpcs --filters "Name=tag:lab-id,Values=$lab" --query 'Vpcs[].VpcId' --output text) || return 0
  [ -n "$vpc" ] && [ "$vpc" != None ] || return 0
  [ "$(wc -w <<<"$vpc")" -eq 1 ] || { echo "More than one VPC tagged $lab; left their default groups untagged." >&2; return 0; }
  sg=$(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$vpc" "Name=group-name,Values=default" \
    --query 'SecurityGroups[].GroupId' --output text) || return 0
  [ -n "$sg" ] && [ "$sg" != None ] || return 0
  aws ec2 create-tags --resources "$sg" --tags "Key=lab-app,Value=$APP" "Key=lab-id,Value=$lab" \
    "Key=lab-created-at,Value=$created" "Key=lab-destroy-after,Value=$expires" \
    || echo "Couldn't tag $sg, the default security group of $vpc. The cleaner can't finish this lab: destroy it with $0 destroy $lab" >&2
}

cmd_up() {
  local expires created lab dir existing p
  expires=$(expiry_from_now "${1:-}")
  need openshift-install
  [ -f "$CONFIG" ] || die "No install config at $CONFIG. Copy install-config.example.yaml there and fill it in."
  for p in LAB_ID LAB_CREATED_AT LAB_DESTROY_AFTER; do
    grep -q "$p" "$CONFIG" || die "$CONFIG has no $p placeholder. See install-config.example.yaml."
  done
  # One lab at a time, so a forgotten cluster can't quietly double the bill.
  existing=$(resources_json | labs_tsv | cut -f1)
  [ -z "$existing" ] || die "A lab already exists: $(echo $existing). Destroy it first."

  aws sts get-caller-identity --query Arn --output text   # shows which AWS account you are about to spend in
  created=$(now)
  lab=lab-$(date -u +%m%d%H%M)-$(openssl rand -hex 2)
  dir=$HOME/.sno-aws/$lab
  mkdir -p "$dir"
  # The cluster is named after the lab, and the installer puts the tags on everything it makes.
  # The installer consumes (deletes) this filled-in copy.
  sed -e "s/LAB_ID/$lab/g" -e "s/LAB_CREATED_AT/$created/g" -e "s/LAB_DESTROY_AFTER/$expires/g" \
    "$CONFIG" > "$dir/install-config.yaml"

  echo "Installing $lab (about 45 minutes). It expires $expires."
  # THE line that starts billing.
  local ok=yes
  openshift-install create cluster --dir "$dir" --log-level=info || ok=
  tag_default_sg "$lab" "$created" "$expires"
  [ -n "$ok" ] || die "Install of $lab failed. Its resources are tagged, so it is torn down at $expires, or now with: $0 destroy $lab"
  echo "Up: $lab, expires $expires."
  echo "export KUBECONFIG=$dir/auth/kubeconfig"
  echo "kubeadmin password: $dir/auth/kubeadmin-password"
}

cmd_check() {
  local labs t_now lab created expires count left secs
  labs=$(resources_json | labs_tsv)
  [ -n "$labs" ] || { echo "No labs found."; return; }
  t_now=$(date -u +%s)
  printf '%-22s %-21s %-21s %-12s %s\n' LAB CREATED EXPIRES LEFT RESOURCES
  while IFS=$'\t' read -r lab created expires count; do
    left="no expiry"
    if [ "$expires" != "?" ]; then
      left=EXPIRED
      secs=$(( $(date -u -d "$expires" +%s) - t_now ))
      [ "$secs" -gt 0 ] && left="$((secs / 3600))h $((secs % 3600 / 60))m"
    fi
    printf '%-22s %-21s %-21s %-12s %s\n' "$lab" "$created" "$expires" "$left" "$count"
  done <<<"$labs"
  echo "(Deleted resources can still be listed for a few minutes.)"
}

# Sets lab-destroy-after on up to 20 ARNs (the Tagging API's limit per call).
# The Tagging API still lists resources the cluster already deleted, like the install's
# bootstrap volume, so a "NotFound" failure is skipped; any other failure stops.
retag() {
  local expires=$1 failed; shift
  failed=$(aws resourcegroupstaggingapi tag-resources --resource-arn-list "$@" \
    --tags "lab-destroy-after=$expires" --output json \
    | jq -c '.FailedResourcesMap // {} | with_entries(select((.value.ErrorCode // "") | test("NotFound$") | not))')
  [ "$failed" = "{}" ] || die "Some resources weren't retagged: $failed"
}

cmd_destroy_in() {
  local expires lab arns arn batch=()
  expires=$(expiry_from_now "${1:-}")
  lab=$(pick_lab "${2:-}")
  arns=$(resources_json | lab_arns "$lab")
  [ -n "$arns" ] || die "No resources found for $lab."
  while read -r arn; do
    batch+=("$arn")
    [ "${#batch[@]}" -lt 20 ] || { retag "$expires" "${batch[@]}"; batch=(); }
  done <<<"$arns"
  [ "${#batch[@]}" -eq 0 ] || retag "$expires" "${batch[@]}"
  echo "$lab now expires $expires."
}

# Tears one lab down with openshift-install. The installer's own metadata.json isn't needed:
# it is rebuilt from the tags, so this works from any machine, even after a failed install.
destroy_lab() {
  local lab=$1 json=$2 infra cluster_id dir
  need openshift-install
  infra=$(jq -r --arg lab "$lab" '[.ResourceTagMappingList[] | (.Tags | from_entries)
      | select(.["lab-id"] == $lab) | keys[] | capture("^kubernetes\\.io/cluster/(?<id>.+)$").id]
      | unique | .[]' <<<"$json")
  cluster_id=$(jq -r --arg lab "$lab" '[.ResourceTagMappingList[] | (.Tags | from_entries)
      | select(.["lab-id"] == $lab) | .openshiftClusterID // empty] | unique | .[]' <<<"$json")
  if [ "$(wc -w <<<"$infra")" -ne 1 ]; then
    echo "Can't tell which cluster $lab is (cluster ids found: ${infra:-none}); left it." >&2
    return 1
  fi
  [ "$(wc -w <<<"$cluster_id")" -le 1 ] || cluster_id=""

  echo "Destroying $lab (cluster $infra):"
  dir=$(mktemp -d)
  # The installer deletes every resource that carries any one of these tags. Each belongs only to this lab.
  jq -n --arg lab "$lab" --arg infra "$infra" --arg cid "$cluster_id" --arg region "$AWS_REGION" '{
    clusterName: $lab, clusterID: $cid, infraID: $infra,
    aws: {region: $region, clusterDomain: "", identifier: ([
      {"lab-id": $lab},
      {("kubernetes.io/cluster/" + $infra): "owned"},
      {("sigs.k8s.io/cluster-api-provider-aws/cluster/" + $infra): "owned"}
    ] + (if $cid == "" then [] else [{openshiftClusterID: $cid}] end))}}' > "$dir/metadata.json"
  # THE line that stops billing. Safe to re-run if it fails partway.
  if ! openshift-install destroy cluster --dir "$dir" --log-level=info </dev/null; then
    echo "Destroy of $lab failed; run it again. Its log is in $dir." >&2
    return 1
  fi
  rm -rf -- "$dir"
  echo "Destroyed $lab."
}

cmd_destroy() {
  [ -n "${1:-}" ] || die "Name a lab, or use --expired."
  local json labs t_now lab expires failed=0 found=0
  json=$(resources_json)
  labs=$(labs_tsv <<<"$json")
  if [ "$1" != --expired ]; then
    cut -f1 <<<"$labs" | grep -qxF -- "$1" || die "No resources found for $1."
    destroy_lab "$1" "$json"; return
  fi
  t_now=$(date -u +%s)
  while IFS=$'\t' read -r lab _ expires _; do
    [ -n "$lab" ] || continue
    # A lab with no expiry tag is left alone; tag it with destroy-in to put it under cleanup.
    [ "$expires" = "?" ] && { echo "$lab has no expiry tag; left it."; continue; }
    [ "$(date -u -d "$expires" +%s)" -le "$t_now" ] || continue
    found=1
    destroy_lab "$lab" "$json" || failed=1
  done <<<"$labs"
  [ "$found" = 1 ] || echo "Nothing has expired."
  return $failed
}

case "${1:-}" in
  up)      shift; cmd_up "$@" ;;
  check)   shift; cmd_check ;;
  destroy-in) shift; cmd_destroy_in "$@" ;;
  destroy) shift; cmd_destroy "$@" ;;
  *) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
