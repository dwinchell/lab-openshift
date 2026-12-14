#!/usr/bin/env bash
# Tags lab resources with an expiry, then shows them, reschedules their destroy time, or destroys them.
# First pass: "up" makes free stand-in resources (an SQS queue and an SNS topic), not a cluster.
#
#   ./lab-ctl.sh up <duration>               make a lab that expires <duration> from now
#   ./lab-ctl.sh check                       list labs and when each expires
#   ./lab-ctl.sh destroy-in <duration> [lab] set a lab to expire <duration> from now (later or sooner)
#   ./lab-ctl.sh destroy <lab>               delete one lab's resources
#   ./lab-ctl.sh destroy --expired           delete every lab past its expiry (the cleanup run)
#
# <duration> is minutes or hours: 30m, 4h. [lab] can be left out when only one lab exists.
# Tags on every resource:
#   lab-app=lab-openshift  lab-id=<lab>  lab-created-at=<UTC time>  lab-destroy-after=<UTC time>
set -euo pipefail

APP=lab-openshift
export AWS_REGION=${AWS_REGION:-us-east-1}

die() { echo "$*" >&2; exit 1; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# "30m" or "4h" -> the UTC time that far from now
expiry_from_now() {
  [[ "${1:-}" =~ ^([0-9]+)([mh])$ ]] || die "Give a duration like 30m or 4h."
  local n=${BASH_REMATCH[1]} unit=minutes
  [ "${BASH_REMATCH[2]}" = h ] && unit=hours
  date -u -d "+$n $unit" +%Y-%m-%dT%H:%M:%SZ
}

# Every resource tagged for this app, one line each: ARN <tab> lab-id <tab> created-at <tab> destroy-after
list_resources() {
  aws resourcegroupstaggingapi get-resources --tag-filters "Key=lab-app,Values=$APP" --output json |
    jq -r '.ResourceTagMappingList[] | (.Tags | from_entries) as $t |
      [.ResourceARN, $t["lab-id"] // "?", $t["lab-created-at"] // "?", $t["lab-destroy-after"] // "?"] | @tsv'
}

# The lab named, or the only lab there is
pick_lab() {
  if [ -n "${1:-}" ]; then echo "$1"; return; fi
  local labs; labs=$(list_resources | cut -f2 | sort -u)
  [ -n "$labs" ] || die "No labs found."
  [ "$(wc -l <<<"$labs")" -eq 1 ] || die "More than one lab; name one: $(echo $labs)"
  echo "$labs"
}

cmd_up() {
  local expires lab created
  expires=$(expiry_from_now "${1:-}")
  created=$(now)
  lab=lab-$(date -u +%m%d%H%M)-$(openssl rand -hex 2)
  aws sqs create-queue --queue-name "$lab" --query QueueUrl --output text \
    --tags "lab-app=$APP,lab-id=$lab,lab-created-at=$created,lab-destroy-after=$expires" >/dev/null
  aws sns create-topic --name "$lab" --query TopicArn --output text \
    --tags "Key=lab-app,Value=$APP" "Key=lab-id,Value=$lab" \
           "Key=lab-created-at,Value=$created" "Key=lab-destroy-after,Value=$expires" >/dev/null
  echo "Made $lab (an SQS queue and an SNS topic). Expires $expires."
}

cmd_check() {
  local rows; rows=$(list_resources)
  [ -n "$rows" ] || { echo "No labs found."; return; }
  local t_now; t_now=$(date -u +%s)
  # One line per lab: id, created, expires, time left, resource count
  printf '%-22s %-21s %-21s %-12s %s\n' LAB CREATED EXPIRES LEFT RESOURCES
  cut -f2- <<<"$rows" | sort | uniq -c | while read -r count lab created expires; do
    local left=EXPIRED
    if [ "$expires" != "?" ]; then
      local secs=$(( $(date -u -d "$expires" +%s) - t_now ))
      [ "$secs" -gt 0 ] && left="$((secs / 3600))h $((secs % 3600 / 60))m"
    else
      left="no expiry"
    fi
    printf '%-22s %-21s %-21s %-12s %s\n' "$lab" "$created" "$expires" "$left" "$count"
  done
  echo "(Deleted resources can still be listed for a few minutes.)"
}

cmd_destroy_in() {
  local expires lab arns failed
  expires=$(expiry_from_now "${1:-}")
  lab=$(pick_lab "${2:-}")
  arns=$(list_resources | awk -F'\t' -v l="$lab" '$2 == l {print $1}')
  [ -n "$arns" ] || die "No resources found for $lab."
  # shellcheck disable=SC2086  # one argument per ARN
  failed=$(aws resourcegroupstaggingapi tag-resources --resource-arn-list $arns \
    --tags "lab-destroy-after=$expires" --output json | jq -c '.FailedResourcesMap // {}')
  [ "$failed" = "{}" ] || die "Some resources weren't retagged: $failed"
  echo "$lab now expires $expires."
}

# Deletes one resource by ARN. Only the stand-in types are known so far.
delete_arn() {
  local arn=$1 service name account
  IFS=: read -r _ _ service _ account name <<<"$arn"
  case "$service" in
    sqs) aws sqs delete-queue --queue-url "https://sqs.$AWS_REGION.amazonaws.com/$account/$name" || return 1 ;;
    sns) aws sns delete-topic --topic-arn "$arn" || return 1 ;;
    *)   echo "  Don't know how to delete $arn; left it."; return 1 ;;
  esac
  echo "  Deleted $arn"
}

destroy_lab() {
  local lab=$1 arn arns failed=0
  arns=$(list_resources | awk -F'\t' -v l="$lab" '$2 == l {print $1}')
  echo "Destroying $lab:"
  for arn in $arns; do
    delete_arn "$arn" || failed=1
  done
  return $failed
}

cmd_destroy() {
  [ -n "${1:-}" ] || die "Name a lab, or use --expired."
  local rows t_now lab expires failed=0 found=0
  rows=$(list_resources)
  if [ "$1" != --expired ]; then
    cut -f2 <<<"$rows" | grep -qxF -- "$1" || die "No resources found for $1."
    destroy_lab "$1"; return
  fi
  t_now=$(date -u +%s)
  while IFS=$'\t' read -r lab expires; do
    # A lab with no expiry tag is left alone; tag it with destroy-in to put it under cleanup.
    [ "$expires" = "?" ] && { echo "$lab has no expiry tag; left it."; continue; }
    [ "$(date -u -d "$expires" +%s)" -le "$t_now" ] || continue
    found=1
    destroy_lab "$lab" || failed=1
  done < <(cut -f2,4 <<<"$rows" | sort -u | grep -v '^$')
  [ "$found" = 1 ] || echo "Nothing has expired."
  return $failed
}

case "${1:-}" in
  up)      shift; cmd_up "$@" ;;
  check)   shift; cmd_check ;;
  destroy-in) shift; cmd_destroy_in "$@" ;;
  destroy) shift; cmd_destroy "$@" ;;
  *) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
