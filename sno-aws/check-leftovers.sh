#!/usr/bin/env bash
# Read-only: lists anything still billing. Changes nothing.
# Usage: ./check-leftovers.sh [infraID]   (infraID is in metadata.json; omit it to sweep the whole region)
set -uo pipefail
REGION=${REGION:-us-east-1}
aws() { command aws --region "$REGION" --output table "$@"; }

if [ -n "${1:-}" ]; then
  echo "== Anything still tagged for cluster $1 (can lag a few minutes after deletion)"
  aws resourcegroupstaggingapi get-resources \
    --tag-filters "Key=kubernetes.io/cluster/$1,Values=owned" \
    --query 'ResourceTagMappingList[].ResourceARN'
fi

echo "== Running or stopped EC2 instances"
aws ec2 describe-instances --filters Name=instance-state-name,Values=pending,running,stopping,stopped \
  --query 'Reservations[].Instances[].[InstanceId,InstanceType,State.Name,Tags[?Key==`Name`]|[0].Value]'
echo "== NAT gateways (about \$33/month each)"
aws ec2 describe-nat-gateways --filter Name=state,Values=pending,available \
  --query 'NatGateways[].[NatGatewayId,State,VpcId]'
echo "== Elastic IPs (about \$3.60/month each)"
aws ec2 describe-addresses --query 'Addresses[].[PublicIp,AllocationId,AssociationId]'
echo "== Load balancers"
aws elbv2 describe-load-balancers --query 'LoadBalancers[].[LoadBalancerName,Type]'
aws elb describe-load-balancers --query 'LoadBalancerDescriptions[].LoadBalancerName'
echo "== Unattached EBS volumes"
aws ec2 describe-volumes --filters Name=status,Values=available --query 'Volumes[].[VolumeId,Size]'
echo "== Route 53 hosted zones (your base-domain zone is expected to stay)"
aws route53 list-hosted-zones --query 'HostedZones[].[Name,Config.PrivateZone]'
