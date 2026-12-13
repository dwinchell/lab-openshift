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
Three workflows in `.github/workflows/` do the same job as `up.sh` and `down.sh`, plus a snooze:
- **SNO up** (manual): waits for your approval, makes an access key for the `sno-installer-ci` user, installs the cluster with it, then deletes the key and the cluster's copy of it, and saves the install folder to a private S3 bucket under `current/`. Last, it sets an AWS teardown timer for `SNO_MAX_HOURS` (default 6) after the install started. The installer's output, which includes the kubeadmin password, goes to that bucket as `current/create.log`, never to the Actions log. This repo is public, so anyone can read its Actions logs.
- **SNO down** (manual): deletes any key left on `sno-installer-ci` (from a cancelled run), restores the install folder from S3, runs `openshift-install destroy cluster`, deletes `current/` only after destroy succeeds, then clears the teardown timer.
- **SNO snooze** (manual): pushes the teardown timer back by the hours you enter (1 to 24, default 2). Run it as often as you need.

The teardown timer is an EventBridge Scheduler one-time schedule named `sno-lab-teardown` in your AWS account. When it fires it starts the CodeBuild project `sno-lab-teardown`, which runs `aws-teardown/buildspec.yml`: the same destroy as SNO down, then the schedule deletes itself. It lives in AWS, so it fires even though GitHub's own scheduled workflows are best-effort and can be skipped. The build only destroys the cluster the timer was set for (it compares `created-at`), so an old timer can't take down a newer cluster. A firing costs about 5 cents of CodeBuild time.

Use either the local scripts or the workflows for a given cluster, not both: they keep state in different places.

### One-time setup (run in CloudShell, inside the `lab-openshift` clone)
Your AWS account ID never goes in this repo. The commands below fill it in at run time, and the role ARN, which contains it, is stored as a GitHub secret. The workflows also mask it in their logs.
1. Let AWS trust GitHub's sign-in tokens:
   ```
   aws iam create-open-id-connect-provider --url https://token.actions.githubusercontent.com --client-id-list sts.amazonaws.com
   ```
2. Create the state bucket with a random suffix. S3 bucket names are shared by every AWS account, so a fixed name written in this public repo could be created by someone else first. New S3 buckets block public access and are encrypted by default; check both in the S3 console.
   ```
   BUCKET=sno-lab-state-$(openssl rand -hex 4)
   aws s3api create-bucket --bucket "$BUCKET" --region us-east-1
   echo "$BUCKET"   # this name goes in the SNO_STATE_BUCKET variable in step 6
   ```
   Both workflows also check that the bucket belongs to your account before using it.
3. Create the role GitHub assumes. `github-actions/trust-policy.json` lets only this repo's `sno-lab` and `sno-lab-teardown` environments use it. GitHub identifies the repo by name plus its numeric owner and repo IDs (`dwinchell@2573466/lab-openshift@1492017807`), which it does for repos made after July 15, 2026; a fork or a renamed repo has different IDs and needs its own. Its `<ACCOUNT_ID>` placeholder is filled in a temporary copy, so the file in the repo keeps the placeholder:
   ```
   ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
   sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" sno-aws/github-actions/trust-policy.json > /tmp/trust-policy.json
   aws iam create-role --role-name sno-lab-github --max-session-duration 7200 \
     --assume-role-policy-document file:///tmp/trust-policy.json
   ```
   Then give it two inline policies. The first is Red Hat's installer list without the mint-mode statement, which the role uses to tear clusters down and read the state bucket. The second lets it make, list and delete access keys on `sno-installer-ci` only:
   ```
   jq '.Statement |= map(select(.Sid != "IamMintMode"))' sno-aws/github-actions/installer-policy.json > /tmp/role-policy.json
   aws iam put-role-policy --role-name sno-lab-github --policy-name openshift-installer \
     --policy-document file:///tmp/role-policy.json
   aws iam put-role-policy --role-name sno-lab-github --policy-name ci-run-keys \
     --policy-document file://sno-aws/github-actions/ci-key-policy.json
   ```
   `installer-policy.json` holds the permissions from Red Hat's "Required AWS permissions for the IAM user" list (OpenShift 4.22 docs, "Configuring an AWS account"), one statement per doc group, including the mint-mode extras (`iam:CreateUser`, `iam:CreateAccessKey`) and the optional quota check. If you change `OCP_VERSION` to another release, compare the list in that version's docs.
4. Create the user the installer runs as. It gets the same `openshift-installer` managed policy as `sno-installer` from local setup step 1 (create that policy first if you skipped local setup). Don't make keys for it yourself: each SNO up run makes one and deletes it, and both workflows delete any key they find on this user.
   ```
   aws iam create-user --user-name sno-installer-ci
   aws iam attach-user-policy --user-name sno-installer-ci \
     --policy-arn "arn:aws:iam::$ACCOUNT_ID:policy/openshift-installer"
   ```

   Why a key per run: the installer only accepts fixed access keys, not the temporary credentials GitHub's OIDC sign-in gives, unless the cluster uses Manual mode. With `credentialsMode: Mint`, the cluster uses that key during install to create its own IAM users for each component. Once install finishes, the workflow deletes the `aws-creds` secret in `kube-system` (Red Hat documents removing it after install on AWS) and the key itself, so no long-lived key is stored in GitHub or the cluster. The cluster then can't make credentials for operators you add later, which doesn't matter for a lab that lives a few hours. Destroy deletes the component users too. This hasn't been tested yet.
5. In GitHub, Settings > Environments:
   - `sno-lab`: add yourself as a required reviewer, and limit deployment branches to `main`.
   - `sno-lab-teardown`: limit deployment branches to `main`; no reviewer, so SNO down and SNO snooze run without waiting.
6. Secrets and variables:
   - Repository secret `AWS_ROLE_ARN`: the output of `aws iam get-role --role-name sno-lab-github --query Role.Arn --output text`. Paste it into the secret only; don't commit it.
   - Environment secret on `sno-lab` only, `SNO_INSTALL_CONFIG`: the whole filled-in install-config.yaml (it holds your pull secret, so teardown can't read it)
   - Repository variables: `SNO_STATE_BUCKET`: the bucket name from step 2, just the name (e.g. `sno-lab-state-1a2b3c4d`), not an ARN or `s3://` path; optional `AWS_REGION` (default us-east-1), `OCP_VERSION` (default `stable`, the newest release; set `stable-4.22` to stay on the version that `installer-policy.json` was copied from, since a newer release may need different permissions), `SNO_MAX_HOURS` (default 6, hours from the start of SNO up until the teardown timer fires)
7. Set up the teardown timer. In the same CloudShell session as step 3 (so `ACCOUNT_ID` is set), with your bucket name from step 2:
   ```
   BUCKET=<your bucket name>
   echo "bucket=$BUCKET account=${ACCOUNT_ID:+set}"   # both must be filled in before going on
   sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" sno-aws/aws-teardown/build-trust.json > /tmp/build-trust.json
   sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" sno-aws/aws-teardown/scheduler-trust.json > /tmp/scheduler-trust.json
   sed "s/<BUCKET>/$BUCKET/" sno-aws/aws-teardown/build-policy.json > /tmp/build-policy.json

   # The role the teardown build runs as: the installer's permissions (to destroy), the state bucket, its own logs
   aws iam create-role --role-name sno-lab-teardown-build --assume-role-policy-document file:///tmp/build-trust.json
   aws iam attach-role-policy --role-name sno-lab-teardown-build \
     --policy-arn "arn:aws:iam::$ACCOUNT_ID:policy/openshift-installer"
   aws iam put-role-policy --role-name sno-lab-teardown-build --policy-name state-and-logs \
     --policy-document file:///tmp/build-policy.json

   # The role the schedule uses: may only start the teardown build, with no replacement commands
   aws iam create-role --role-name sno-lab-teardown-scheduler --assume-role-policy-document file:///tmp/scheduler-trust.json
   aws iam put-role-policy --role-name sno-lab-teardown-scheduler --policy-name start-teardown \
     --policy-document file://sno-aws/aws-teardown/scheduler-policy.json

   sleep 15   # new roles take a few seconds before CodeBuild accepts them
   aws codebuild create-project --name sno-lab-teardown \
     --source "$(jq -n --rawfile b sno-aws/aws-teardown/buildspec.yml '{type: "NO_SOURCE", buildspec: $b}')" \
     --artifacts type=NO_ARTIFACTS \
     --environment "$(jq -n --arg b "$BUCKET" '{type: "LINUX_CONTAINER", image: "aws/codebuild/amazonlinux-x86_64-standard:5.0",
         computeType: "BUILD_GENERAL1_SMALL", environmentVariables: [{name: "BUCKET", value: $b, type: "PLAINTEXT"}]}')" \
     --service-role "arn:aws:iam::$ACCOUNT_ID:role/sno-lab-teardown-build" \
     --timeout-in-minutes 60 --query project.name

   # Let the GitHub role set, read and delete that one schedule
   aws iam put-role-policy --role-name sno-lab-github --policy-name teardown-timer \
     --policy-document file://sno-aws/aws-teardown/github-timer-policy.json
   ```
   If you change `buildspec.yml` later, update the project too: `aws codebuild update-project --name sno-lab-teardown --source "$(jq -n --rawfile b sno-aws/aws-teardown/buildspec.yml '{type: "NO_SOURCE", buildspec: $b}')"`.

### Using it
Actions > SNO up > Run workflow, then approve the run. When it finishes, the login details are in the S3 bucket, not in the Actions log. From WSL Fedora or CloudShell, with `<bucket>` as your bucket:
```
aws s3 cp s3://<bucket>/current/create.log - | grep -E 'web-console|kubeadmin'   # console URL, then user kubeadmin and its password
aws s3 cp s3://<bucket>/current/auth/kubeconfig ~/.sno-aws/kubeconfig              # for oc
export KUBECONFIG=~/.sno-aws/kubeconfig && oc whoami --show-console
```
The console URL is `https://console-openshift-console.apps.<name>.<baseDomain>` and the user name is `kubeadmin`; the password is also at `current/auth/kubeadmin-password`. You can download either file in the S3 console instead. Expect a certificate warning in the browser (self-signed). The `sno-installer` user from local setup can read the bucket (Red Hat's list includes `s3:GetObject` on all buckets), and so can CloudShell.

SNO up ends with "Teardown set for <time> UTC". Need longer? Actions > SNO snooze > Run workflow, with the hours to add. When done: Actions > SNO down > Run workflow. Delete `~/.sno-aws/kubeconfig` afterwards; it stops working once the cluster is gone.

If the timer fired, the build's output is in CodeBuild > Build projects > sno-lab-teardown > Build history. If its destroy failed, it saves `current/destroy.log` to the bucket and leaves the state in place; run SNO down. To see whether a timer is set: `aws scheduler get-schedule --name sno-lab-teardown --query ScheduleExpression`. The timer is a backstop; keep the AWS Budget alert too.

## Lines that matter for safety
- `up.sh`: `openshift-install create cluster` starts billing. `aws sts get-caller-identity` shows which account first. It refuses to run if `~/.sno-aws/current` exists (a cluster may still be up).
- `down.sh`: `openshift-install destroy cluster` deletes only resources tagged with this cluster's ID, using `metadata.json` in the install folder. Keep that folder until destroy has finished.
- `check-leftovers.sh`: only `describe`/`list`/`get` calls. Changes nothing.
- Nothing in these scripts deletes files except `rm ~/.sno-aws/current` (a one-line pointer file).
- Workflows: `id-token: write` only lets a job ask AWS for short-lived credentials. `environment: sno-lab` is what makes every install wait for your approval. The `> cluster/create.log` redirect keeps the kubeadmin password out of the public Actions log. `aws s3 rm` in SNO down runs only after destroy succeeded. The run key is masked in the log, lives only in the runner's temp folder, and the last step of SNO up deletes it even when the install fails. The teardown timer step in SNO up runs even when the install fails, so a half-built cluster also gets torn down.
- Teardown timer: the GitHub role can only touch the one schedule named `sno-lab-teardown` and hand it the `sno-lab-teardown-scheduler` role. That role can only start the `sno-lab-teardown` build, and `scheduler-policy.json` denies starting it with a replacement buildspec or with any variable other than `EXPECT_CREATED_AT` and `OCP_VERSION`, so the commands that run are always the ones in the CodeBuild project. The build deletes the state from S3 only after destroy succeeded, same as SNO down.

## Teardown checklist
- [ ] `./down.sh` ended with "Destroyed ..."
- [ ] `check-leftovers.sh` shows no instances, NAT gateways, Elastic IPs, load balancers or unattached volumes (the tag list can lag a few minutes)
- [ ] Only your base-domain zone remains in Route 53
- [ ] If destroy failed: re-run `./down.sh` (it is safe to repeat). Don't delete the install folder until it succeeds.
- [ ] Next day, glance at AWS Cost Explorer for the session's total
