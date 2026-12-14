# Single Node OpenShift on AWS, on demand

Co-developed with Claude.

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

## Running from Windows (WSL2 + Fedora)
`openshift-install` only runs on Linux or macOS, and these scripts are bash, so on Windows run everything inside WSL2 with Fedora (an official WSL distro).

1. In PowerShell: `wsl --update`, then `wsl --list --online` and install the newest Fedora it lists, e.g. `wsl --install FedoraLinux-43`. (First time using WSL at all: run `wsl --install --no-distribution` as administrator and restart first.) Open Fedora and pick a user name; that user can `sudo`.
2. In Fedora: `sudo dnf install -y awscli2 jq git unzip tar` then `aws --version` (should say aws-cli/2.x).
3. In your Windows browser, signed in with your personal Red Hat account, open console.redhat.com/openshift/install/aws and download the **Linux x86_64** OpenShift installer and command-line tools (`oc`), plus your pull secret. Then in Fedora, with `<you>` as your Windows user name:
   ```
   mkdir -p ~/bin ~/.sno-aws
   tar -xzf /mnt/c/Users/<you>/Downloads/openshift-install-linux.tar.gz -C ~/bin openshift-install
   tar -xzf /mnt/c/Users/<you>/Downloads/openshift-client-linux.tar.gz -C ~/bin oc kubectl
   cp /mnt/c/Users/<you>/Downloads/pull-secret.txt ~/.sno-aws/
   ```
   File names can differ slightly by version; use the ones in your Downloads folder. Fedora puts `~/bin` on your PATH; open a new terminal if `openshift-install version` isn't found.
4. Clone this repo inside the Linux home (`cd ~ && git clone ...`), not under `/mnt/c`. The scripts keep the install folder in `~/.sno-aws`, which also stays on the Linux side, and that folder holds `metadata.json` and your cluster credentials.
5. Continue with "One-time setup" below; step 1 there ends with `aws configure` in Fedora.

## One-time setup
1. AWS account and an IAM user for the installer. Sign in to your personal AWS account in the browser and open CloudShell (the `>_` icon at the top of the console). It is already signed in as you and has the `aws` CLI and `git`. In CloudShell:
   ```
   git clone https://github.com/dwinchell/lab-openshift && cd lab-openshift
   aws iam create-user --user-name sno-installer
   POLICY_ARN=$(aws iam create-policy --policy-name openshift-installer \
     --policy-document "$(jq -c . sno-aws/github-actions/installer-policy.json)" \
     --query Policy.Arn --output text)
   aws iam attach-user-policy --user-name sno-installer --policy-arn "$POLICY_ARN"
   aws iam create-access-key --user-name sno-installer
   ```
   The policy is Red Hat's installer permission list (see "Running from GitHub Actions" below for the source). It goes on as a managed policy because a user's inline policies are capped at 2,048 characters; compacted, this one is about 6,100 of the 6,144 a managed policy allows.
   `create-access-key` prints an `AccessKeyId` and `SecretAccessKey` once. On the machine that runs the scripts (WSL Fedora on Windows), run `aws configure --profile sno`, paste both, set the region to `us-east-1`, then `export AWS_PROFILE=sno` (add it to `~/.bashrc` to keep it). `aws sts get-caller-identity` should end in `user/sno-installer`. Close CloudShell afterwards; the secret isn't shown again, so if you lose it, delete the key and make a new one.
   Use these access keys, not `aws login` or an SSO (IAM Identity Center) profile. Those give temporary credentials, and the installer rejects them with "AWS credentials provided by ... are not valid for Mint credentials mode". It only accepts temporary credentials in Manual mode, which this setup doesn't use.
2. Public Route 53 hosted zone for your base domain. If you own a domain elsewhere, use a subdomain of it, e.g. `lab.example.com`. In CloudShell: `aws route53 create-hosted-zone --name lab.example.com --caller-reference $(date +%s)`. It prints four `NameServers`; at your domain's DNS provider, add an `NS` record for `lab` pointing to those four. `dig NS lab.example.com +short` should then list them. Put `lab.example.com` as `baseDomain` in your install config.
3. `openshift-install`, `aws` CLI v2 and `jq` on your PATH.
4. `mkdir -p ~/.sno-aws`, copy `install-config.example.yaml` to `~/.sno-aws/install-config.yaml`, fill in the `<...>` values.
5. Strongly suggested: an AWS Budget alert (e.g. $10/month) so a forgotten cluster emails you.

## Use
```
bash up.sh      # ~45 min; prints the KUBECONFIG line
bash down.sh    # destroys, then runs check-leftovers.sh
bash check-leftovers.sh   # any time, read-only; no argument = sweep the whole region
```

Logging in after `up.sh`:
- **Console URL and password:** the installer prints both at the end of its output. To see them again: `grep -E 'web-console|kubeadmin' "$(cat ~/.sno-aws/current)/.openshift_install.log" | tail -2`. The user name is `kubeadmin`, and the password is also in `auth/kubeadmin-password` in the cluster folder.
- **The URL** is always `https://console-openshift-console.apps.<name>.<baseDomain>`, so `https://console-openshift-console.apps.sno.lab.example.com` for the example config. The browser warns about the certificate, because the cluster uses its own self-signed one; accepting it is expected for a lab.
- **`oc` login:** `export KUBECONFIG=$(cat ~/.sno-aws/current)/auth/kubeconfig`, then `oc whoami --show-console` prints the same URL.

## Running from GitHub Actions (no local machine needed)
Four manual workflows in `.github/workflows/` each run one `lab-ctl.sh` command, so Actions and your shell do exactly the same thing. They sign in to AWS as the `sno-lab-github` role through GitHub's OIDC, so no AWS keys are stored in GitHub.

| Workflow | Runs | Environment |
|----------|------|-------------|
| Lab up | `lab-ctl.sh up <duration>` | `sno-lab`: waits for your approval |
| Lab check | `lab-ctl.sh check` | `sno-lab-teardown` |
| Lab destroy-in | `lab-ctl.sh destroy-in <duration> [lab]` | `sno-lab`: waits for your approval, since it can keep a lab running longer |
| Lab destroy | `lab-ctl.sh destroy <lab>`, or `--expired` | `sno-lab-teardown` |

For now they make and delete the stand-in SQS queue and SNS topic, like `lab-ctl.sh` itself. To install a real cluster, use `up.sh` and `down.sh`. The SNO up and SNO down workflows that installed one from Actions were removed; they are in this repo's history.

### One-time setup (run in CloudShell, inside the `lab-openshift` clone)
If you set up the old SNO workflows, steps 1, 2, 4 and 5 are already done: only step 3 is new.

Your AWS account ID never goes in this repo. The commands below fill it in at run time, and the role ARN, which contains it, is stored as a GitHub secret. The workflows also mask it in their logs.
1. Let AWS trust GitHub's sign-in tokens:
   ```
   aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com
   ```
2. Create the role GitHub assumes. `github-actions/trust-policy.json` lets only this repo's `sno-lab` and `sno-lab-teardown` environments use it. GitHub identifies the repo by name plus its numeric owner and repo IDs (`dwinchell@2573466/lab-openshift@1492017807`); a fork or a renamed repo has different IDs and needs its own. Its `<ACCOUNT_ID>` placeholder is filled in a temporary copy:
   ```
   ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
   ```
   ```
   sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" sno-aws/github-actions/trust-policy.json > /tmp/trust-policy.json
   ```
   ```
   aws iam create-role --role-name sno-lab-github --assume-role-policy-document file:///tmp/trust-policy.json
   ```
3. Give the role what `lab-ctl.sh` needs, and nothing else: list and retag resources, create and tag `lab-*` queues and topics in us-east-1, and delete them only when tagged `lab-app=lab-openshift`:
   ```
   aws iam put-role-policy --role-name sno-lab-github --policy-name lab-ctl --policy-document file://sno-aws/github-actions/lab-ctl-policy.json
   ```
4. In GitHub, Settings > Environments:
   - `sno-lab`: add yourself as a required reviewer, and limit deployment branches to `main`.
   - `sno-lab-teardown`: limit deployment branches to `main`; no reviewer, so Lab check and Lab destroy run without waiting.
5. Repository secret `AWS_ROLE_ARN`: the output of `aws iam get-role --role-name sno-lab-github --query Role.Arn --output text`. Paste it into the secret only; don't commit it. Leave the `AWS_REGION` variable unset or `us-east-1`: the policy allows only that region.

Left over from the old SNO workflows, and unused by these: the role's `openshift-installer` and `ci-run-keys` policies, the `sno-installer-ci` user, the state bucket, the `SNO_INSTALL_CONFIG` secret and the `SNO_STATE_BUCKET` variable. For least privilege, remove the two role policies now:
```
aws iam delete-role-policy --role-name sno-lab-github --policy-name openshift-installer
```
```
aws iam delete-role-policy --role-name sno-lab-github --policy-name ci-run-keys
```

### Using it
Actions > Lab up > Run workflow, enter a duration, then approve the run. Lab check shows what's there; the cleaner on the reminder-light server (below) deletes it once it expires, or run Lab destroy.

Keep the AWS Budget alert.

## lab-ctl.sh: expiry tags (first pass, stand-in resources)
`lab-ctl.sh` tags everything a lab makes with when it expires, then lists labs, moves their destroy time later or sooner, or deletes them. For now `up` makes an SQS queue and an SNS topic (both free when idle) instead of a cluster, so the tagging and cleanup can be tested in minutes. It runs as whatever AWS user your shell has; a narrow IAM policy comes later.

Every resource gets four tags: `lab-app=lab-openshift`, `lab-id`, `lab-created-at` and `lab-destroy-after` (UTC, like `2026-12-14T04:43:34Z`).

```
./lab-ctl.sh up 5m                 # make a lab that expires in 5 minutes
./lab-ctl.sh check                 # list labs, when each expires and time left
./lab-ctl.sh destroy-in 4h         # destroy 4 hours from now, later or sooner than before
./lab-ctl.sh destroy-in 1h         # e.g. cut an 8-hour lab down to 1 hour
./lab-ctl.sh destroy --expired     # delete every lab past its expiry
./lab-ctl.sh destroy lab-12140043-73d5
```
Durations are minutes or hours (`30m`, `4h`). `destroy-in` needs a lab id only when more than one lab exists. Region is `AWS_REGION`, default `us-east-1`. Needs GNU `date` and `jq` (both in CloudShell and Fedora).

- `check`, `destroy-in` and `destroy` find resources only through the `lab-app` tag (Resource Groups Tagging API), so anything untagged is never touched.
- `destroy` deletes only types it knows (SQS queues, SNS topics today) and names anything else it found and left. It exits non-zero if any delete failed.
- A lab without a `lab-destroy-after` tag is never deleted by `--expired`.
- AWS can keep listing a deleted resource for a few minutes, so `check` right after `destroy` may still show it, and a second `destroy` may report a delete error for it.

### Automatic cleanup on the reminder-light server
Every 15 minutes a systemd timer on the reminder-light server runs `lab-ctl.sh destroy --expired`. (Fedora's cloud image has no cron daemon; a systemd timer does the same job and logs to the journal.) The files are in `lab-cleaner/`.

What it can do (`lab-cleaner/lab-cleaner-policy.json`, added to the server's instance role):
- `tag:GetResources`, which only lists tags. AWS doesn't let this one be narrowed.
- `sqs:DeleteQueue` and `sns:DeleteTopic`, only in us-east-1, only on names starting `lab-`, and only when the resource is tagged `lab-app=lab-openshift`.

It can't create, retag or read anything else. It runs as its own user, `lab-cleaner`, with no shell and no write access outside `/var/lib/lab-cleaner`. `install.sh` installs `lab-ctl.sh` from a commit id you give it, so the code that deletes things changes only when you run it again.

Set it up (once):

1. In CloudShell, add the policy to the server's role:
   ```
   aws iam put-role-policy --role-name reminder-light-instance --policy-name lab-cleaner --policy-document file://lab-cleaner/lab-cleaner-policy.json
   ```
2. Open a shell on the server: `aws ssm start-session --region us-east-1 --target <instance id>`.
3. On the server, with the commit id from GitHub (the full 40 characters):
   ```
   REF=<commit id>
   ```
   ```
   curl -fsSLo /tmp/lab-cleaner-install.sh https://raw.githubusercontent.com/dwinchell/lab-openshift/$REF/sno-aws/lab-cleaner/install.sh
   ```
   ```
   sudo bash /tmp/lab-cleaner-install.sh $REF
   ```

See what it did: `journalctl -u lab-cleaner --since today` on the server. Run it now: `sudo systemctl start lab-cleaner`.

- reminder-light's Terraform doesn't know about any of this. `terraform apply` leaves the extra policy alone, but if it replaces the instance, the timer is gone: run step 3 again.
- When it starts deleting real clusters, the policy grows. Until then it can't touch a cluster.
- Remove it: on the server `sudo systemctl disable --now lab-cleaner.timer`, and in CloudShell `aws iam delete-role-policy --role-name reminder-light-instance --policy-name lab-cleaner`.

## Lines that matter for safety
- `up.sh`: `openshift-install create cluster` starts billing. `aws sts get-caller-identity` shows which account first. It refuses to run if `~/.sno-aws/current` exists (a cluster may still be up).
- `down.sh`: `openshift-install destroy cluster` deletes only resources tagged with this cluster's ID, using `metadata.json` in the install folder. Keep that folder until destroy has finished.
- `check-leftovers.sh`: only `describe`/`list`/`get` calls. Changes nothing.
- `lab-ctl.sh`: `delete_arn` is the only place that deletes, and it only gets ARNs that carry `lab-app=lab-openshift`. `up` creates only an SQS queue and an SNS topic.
- `lab-cleaner/lab-cleaner-policy.json`: the only deletes it allows are SQS queues and SNS topics named `lab-*` and tagged `lab-app=lab-openshift`.
- Nothing in these scripts deletes files except `rm ~/.sno-aws/current` (a one-line pointer file).
- Workflows: each is one `lab-ctl.sh` call. `id-token: write` only lets a job ask AWS for short-lived credentials. `environment: sno-lab` is what makes Lab up and Lab destroy-in wait for your approval. Inputs reach the script through environment variables, never pasted into the shell command, so an input can't run code.
- `github-actions/lab-ctl-policy.json`: the role can create only `lab-*` queues and topics, and delete only those tagged `lab-app=lab-openshift`.

## Teardown checklist
- [ ] `./down.sh` ended with "Destroyed ..."
- [ ] `check-leftovers.sh` shows no instances, NAT gateways, Elastic IPs, load balancers or unattached volumes (the tag list can lag a few minutes)
- [ ] Only your base-domain zone remains in Route 53
- [ ] If destroy failed: re-run `./down.sh` (it is safe to repeat). Don't delete the install folder until it succeeds.
- [ ] Next day, glance at AWS Cost Explorer for the session's total
