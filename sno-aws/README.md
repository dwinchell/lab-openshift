# Single Node OpenShift on AWS, on demand

Drafts only: nothing here has been run against AWS. Prices are us-east-1 on-demand, read 2026-12-10/11.

## Cost per session

Setup assumed: installer-provisioned SNO, one m6a.2xlarge (8 vCPU, 32 GiB), pinned to one zone.

| Item | Per hour |
|---|---|
| EC2 m6a.2xlarge | $0.346 |
| NAT gateway (1) | $0.045 |
| 2 Network Load Balancers (API internal + external) | $0.045 + tiny NLCU |
| Classic Load Balancer (router) | $0.025 |
| ~3 public IPv4 addresses (NAT, API, router) | $0.015 |
| EBS gp3 120 GiB root | $0.013 |
| **Running total** | **~$0.49/hr** |

One-offs each session:
- Bootstrap node (m6i.xlarge, ~30 min, then deleted): ~$0.10
- NAT data processing for image pulls ($0.045/GB, my guess of 10-20 GB): ~$0.45-0.90
- S3 bootstrap bucket, Route 53 queries: pennies. The private hosted zone the installer makes is free if destroyed within 12 hours.

| Session (wall clock, install time included) | Estimate |
|---|---|
| 3 hours | ~$2.25-2.50 |
| 4 hours | ~$2.75-3.00 |

Install takes ~40-50 min of that; destroy ~10 min.

### Cheaper or pricier variants
- **Not pinning a zone (installer default):** one NAT gateway, Elastic IP and LB address per zone. us-east-1 has up to 6 zones, so roughly +$0.25/hr (~$0.75/hr total), and it can hit the default 5 Elastic IP limit. Pinning is in the example config.
- **m6i.xlarge (4 vCPU, 16 GiB):** ~$0.34/hr, ~$1.85 for 3 h. Red Hat's 4.22 docs allow 4 vCPU but warn of little headroom; older docs said 8 vCPU. Too tight once Compliance Operator scans run.
- **Spot for the node (~$0.13-0.15/hr vs $0.35):** ~$0.28/hr. Not supported for control plane via install-config; needs hand-editing generated manifests, and an interruption kills the whole cluster. Not worth it for a few hours.
- **Stopping the instance instead of destroying:** NAT, LBs, IPs and disk keep billing ~$0.14/hr (~$100/month). Destroy each time.

## What keeps costing between sessions
- Route 53 public hosted zone for your base domain: $0.50/month (plus the domain itself if you register one; a subdomain delegated from a domain you already own works).
- Nothing else, if destroy finished. Leftovers to watch for: NAT gateway ~$33/month, Elastic IP ~$3.60/month, load balancers ~$16-18/month each, unattached EBS volumes $0.08/GB-month.

## Subscription
This is a personal lab: use only your personal Red Hat account and your own AWS account, nothing from work. Get the pull secret while signed in to console.redhat.com/openshift/install with your personal account. Each cluster you install with it gets a 60-day self-supported evaluation. When that lapses, OpenShift Cluster Manager shows "Evaluation expired" (no support), but since you destroy the cluster after each session, every new one starts its own 60-day window.

## Running from Windows (WSL2)
`openshift-install` only runs on Linux or macOS, and these scripts are bash, so on Windows run everything inside WSL2 with Ubuntu.

1. In PowerShell as administrator: `wsl --install` (installs WSL2 with Ubuntu; needs Windows 10 2004+ or Windows 11). Restart, then open Ubuntu and create your Linux user.
2. In Ubuntu: `sudo apt update && sudo apt install -y unzip jq git`
3. AWS CLI v2 (AWS's Linux steps):
   ```
   curl "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" -o awscliv2.zip
   unzip awscliv2.zip && sudo ./aws/install && aws --version
   ```
4. In your Windows browser, signed in with your personal Red Hat account, open console.redhat.com/openshift/install/aws and download the **Linux x86_64** OpenShift installer and command-line tools (`oc`), plus your pull secret. Then in Ubuntu, with `<you>` as your Windows user name:
   ```
   mkdir -p ~/bin ~/.sno-aws
   tar -xzf /mnt/c/Users/<you>/Downloads/openshift-install-linux.tar.gz -C ~/bin openshift-install
   tar -xzf /mnt/c/Users/<you>/Downloads/openshift-client-linux.tar.gz -C ~/bin oc kubectl
   cp /mnt/c/Users/<you>/Downloads/pull-secret.txt ~/.sno-aws/
   ```
   File names can differ slightly by version; use the ones in your Downloads folder. Ubuntu puts `~/bin` on your PATH once it exists; open a new terminal if `openshift-install version` isn't found.
5. Clone this repo inside the Linux home (`cd ~ && git clone ...`), not under `/mnt/c`. The scripts keep the install folder in `~/.sno-aws`, which also stays on the Linux side, and that folder holds `metadata.json` and your cluster credentials.
6. Run `aws configure` and continue with "One-time setup" below.

## One-time setup
1. AWS account with an IAM user for the installer (see "Configuring an AWS account" in the OpenShift docs) and `aws configure`.
2. Public Route 53 hosted zone for your base domain.
3. `openshift-install`, `aws` CLI v2 and `jq` on your PATH.
4. `mkdir -p ~/.sno-aws`, copy `install-config.example.yaml` to `~/.sno-aws/install-config.yaml`, fill in the `<...>` values.
5. Strongly suggested: an AWS Budget alert (e.g. $10/month) so a forgotten cluster emails you.

## Use
```
bash up.sh      # ~45 min; prints the KUBECONFIG line
bash down.sh    # destroys, then runs check-leftovers.sh
bash check-leftovers.sh   # any time, read-only; no argument = sweep the whole region
```

## Lines that matter for safety
- `up.sh`: `openshift-install create cluster` starts billing. `aws sts get-caller-identity` shows which account first. It refuses to run if `~/.sno-aws/current` exists (a cluster may still be up).
- `down.sh`: `openshift-install destroy cluster` deletes only resources tagged with this cluster's ID, using `metadata.json` in the install folder. Keep that folder until destroy has finished.
- `check-leftovers.sh`: only `describe`/`list`/`get` calls. Changes nothing.
- Nothing in these scripts deletes files except `rm ~/.sno-aws/current` (a one-line pointer file).

## Teardown checklist
- [ ] `./down.sh` ended with "Destroyed ..."
- [ ] `check-leftovers.sh` shows no instances, NAT gateways, Elastic IPs, load balancers or unattached volumes (the tag list can lag a few minutes)
- [ ] Only your base-domain zone remains in Route 53
- [ ] If destroy failed: re-run `./down.sh` (it is safe to repeat). Don't delete the install folder until it succeeds.
- [ ] Next day, glance at AWS Cost Explorer for the session's total
