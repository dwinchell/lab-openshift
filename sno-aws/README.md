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
4. `mkdir -p ~/.sno-aws`, copy `install-config.example.yaml` to `~/.sno-aws/install-config.yaml`, fill in the `<...>` values. Leave `LAB_ID`, `LAB_CREATED_AT` and `LAB_DESTROY_AFTER` as they are: `lab-ctl.sh up` fills them in.
   If you already have a config from `up.sh`, change three things to match the example: `metadata.name` becomes `LAB_ID`, the `userTags` become the four `lab-*` tags, and add `propagateUserTags: true`.
5. Strongly suggested: an AWS Budget alert (e.g. $10/month) so a forgotten cluster emails you.

## Use
```
./lab-ctl.sh up 4h                 # ~45 min; installs a cluster that expires in 4 hours, prints the KUBECONFIG line
./lab-ctl.sh check                 # labs, when each expires and time left
./lab-ctl.sh destroy-in 2h         # move the destroy time to 2 hours from now, later or sooner
./lab-ctl.sh destroy <lab>         # tear it down now
./check-leftovers.sh               # any time, read-only; no argument = sweep the whole region
```
More on `lab-ctl.sh` below. It needs the installer's access keys (`AWS_PROFILE=sno`) for `up`; `check`, `destroy-in` and `destroy` work with any credentials that have the permissions.

Logging in after `up`:
- **Console URL and password:** the installer prints both at the end of its output. To see them again: `grep -E 'web-console|kubeadmin' ~/.sno-aws/<lab>/.openshift_install.log | tail -2`. The user name is `kubeadmin`, and the password is also in `~/.sno-aws/<lab>/auth/kubeadmin-password`.
- **The URL** is always `https://console-openshift-console.apps.<lab>.<baseDomain>`, for example `https://console-openshift-console.apps.lab-12140200-ab12.lab.example.com`. The browser warns about the certificate, because the cluster uses its own self-signed one; accepting it is expected for a lab.
- **`oc` login:** `export KUBECONFIG=~/.sno-aws/<lab>/auth/kubeconfig`, then `oc whoami --show-console` prints the same URL.

## Running from GitHub Actions (no local machine needed)
Four manual workflows in `.github/workflows/` each run one `lab-ctl.sh` command, so Actions and your shell do exactly the same thing. They sign in to AWS as the `sno-lab-github` role through GitHub's OIDC, so no AWS keys are stored in GitHub.

| Workflow | Runs | Environment |
|----------|------|-------------|
| Lab up | `lab-ctl.sh up <duration>` | `sno-lab`: waits for your approval |
| Lab check | `lab-ctl.sh check` | `sno-lab-teardown` |
| Lab destroy-in | `lab-ctl.sh destroy-in <duration> [lab]` | `sno-lab`: waits for your approval, since it can keep a lab running longer |
| Lab destroy | `lab-ctl.sh destroy <lab>`, or `--expired` | `sno-lab-teardown` |

Lab up and Lab destroy download `openshift-install` from Red Hat's mirror and check it against the published checksum. The version is the `OCP_VERSION` repository variable, a folder under `mirror.openshift.com/pub/openshift-v4/x86_64/clients/ocp/`: `stable-4.22` if unset, or an exact release like `4.22.3`. Leave it on 4.22 rather than `stable`, which can move to a new major version.

What Lab up does, in order:
1. Checks the `SNO_STATE_BUCKET` bucket belongs to your account, and downloads `openshift-install` and `oc`.
2. Writes the install config from the `SNO_INSTALL_CONFIG` secret.
3. Makes an access key for the `sno-installer-ci` user, because the installer won't take OIDC's temporary credentials.
4. Runs `lab-ctl.sh up <duration>` with that key. Lines with "password" are left out of the log, since the repo is public.
5. Copies the lab's `auth/` folder (kubeconfig and kubeadmin password) and install log to `s3://<state bucket>/<lab>/`, even if the install failed.
6. Deletes the cluster's `aws-creds` secret, its copy of the key, as Red Hat documents for Mint mode.
7. Deletes every key on `sno-installer-ci`, even if a step failed or you cancelled the run.

Lab destroy runs `openshift-install destroy cluster` as the role. Lab destroy-in retags every resource of a lab, which needs each service's own tag permission; the role's `openshift-installer` policy has them. Neither touches the state bucket: delete an old lab's folder there with `aws s3 rm s3://<state bucket>/<lab>/ --recursive` when you like.

Pick a duration of at least 2 hours. The install takes about 45 minutes, and the cleaner deletes a lab once its time is up, even mid-install.

Getting the login details after Lab up (on your machine, with your own AWS credentials):
```
aws s3 cp s3://<state bucket>/<lab>/auth ~/.sno-aws/<lab>/auth --recursive
export KUBECONFIG=~/.sno-aws/<lab>/auth/kubeconfig
```
The console is `https://console-openshift-console.apps.<lab>.<baseDomain>`; the user is `kubeadmin` and the password is in `auth/kubeadmin-password`.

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
3. Let the role list and retag resources by tag (the installer policies below cover the rest):
   ```
   aws iam put-role-policy --role-name sno-lab-github --policy-name lab-ctl --policy-document file://sno-aws/github-actions/lab-ctl-policy.json
   ```
4. In GitHub, Settings > Environments:
   - `sno-lab`: add yourself as a required reviewer, and limit deployment branches to `main`.
   - `sno-lab-teardown`: limit deployment branches to `main`; no reviewer, so Lab check and Lab destroy run without waiting.
5. Repository secret `AWS_ROLE_ARN`: the output of `aws iam get-role --role-name sno-lab-github --query Role.Arn --output text`. Paste it into the secret only; don't commit it. Leave the `AWS_REGION` variable unset or `us-east-1`: the policy allows only that region.

The role also needs the `openshift-installer` and `ci-run-keys` policies, and the role's maximum session must be 2 hours (Lab up asks for that long, since the steps after the install still use it). The `sno-installer-ci` user needs the `openshift-installer` policy. Lab up also uses the state bucket, the `SNO_INSTALL_CONFIG` secret (your filled-in install config, with the `LAB_*` placeholders left in) and the `SNO_STATE_BUCKET` variable. If you set up the old SNO workflows, these are all in place.

### Using it
Actions > Lab up > Run workflow, enter a duration, then approve the run. Lab check shows what's there; the cleaner on the reminder-light server (below) deletes it once it expires, or run Lab destroy.

Keep the AWS Budget alert.

## lab-ctl.sh: labs with an expiry
`lab-ctl.sh up` installs a cluster named after the lab (like `lab-12140200-ab12`) and puts four tags on every AWS resource: `lab-app=lab-openshift`, `lab-id`, `lab-created-at` and `lab-destroy-after` (UTC, like `2026-12-14T04:43:34Z`). The installer adds them through `userTags` in the install config, and `propagateUserTags` makes the cluster add them to what it creates later, such as load balancers and volumes.

```
./lab-ctl.sh up 4h                 # install a cluster that expires in 4 hours (~45 min)
./lab-ctl.sh check                 # list labs, when each expires and time left
./lab-ctl.sh destroy-in 8h         # destroy 8 hours from now, later or sooner than before
./lab-ctl.sh destroy-in 1h         # e.g. cut an 8-hour lab down to 1 hour
./lab-ctl.sh destroy --expired     # tear down every lab past its expiry
./lab-ctl.sh destroy lab-12140200-ab12
```
Durations are minutes or hours (`30m`, `4h`). `destroy-in` needs a lab id only when more than one lab exists. Region is `AWS_REGION`, default `us-east-1`. The install config is `~/.sno-aws/install-config.yaml`, or `LAB_INSTALL_CONFIG`. Needs `openshift-install` (for `up` and `destroy`), GNU `date`, `jq` and `openssl`.

- One lab at a time: `up` refuses to start while a lab that hasn't expired exists, or one with no expiry tag. An expired lab doesn't block it, because AWS can keep listing its deleted resources for hours. While such leftovers are listed, `destroy-in` and Lab destroy-in need the new lab's id.
- The install folder is `~/.sno-aws/<lab>`. `destroy` doesn't need it: it rebuilds the installer's `metadata.json` from the tags and runs `openshift-install destroy cluster`, so a lab can be torn down from any machine, even after a failed install.
- If `up` fails, everything it made is already tagged, so it's torn down at its expiry like any other lab, or right away with `destroy`.
- AWS makes a default security group with every VPC and doesn't tag it, and `destroy` has to clear its rules before it can delete the VPC. So after the install, pass or fail, `up` tags the lab VPC's default group too. A Lab up cancelled mid-install skips that step, and the cleaner then leaves the VPC: tear that lab down with `destroy` from your machine.
- A lab's expiry is the one on its VPC. Things the cluster creates after a `destroy-in` copy the tags it was installed with, so they can carry an older time; the VPC's time wins. A failed install with no VPC uses the latest time on any of its resources.
- `check`, `destroy-in` and `destroy` find labs only through the `lab-app` tag (Resource Groups Tagging API). That API keeps listing a deleted VPC endpoint for many hours, so a tagged VPC endpoint counts only while EC2 still has it.
- A lab without a `lab-destroy-after` tag is never torn down by `--expired`.
- AWS can keep listing a deleted resource for a few minutes, so `check` right after `destroy` may still show it.

### Automatic cleanup on the reminder-light server
Every 15 minutes a systemd timer on the reminder-light server runs `lab-ctl.sh destroy --expired`, which runs `openshift-install destroy cluster` for each expired lab. (Fedora's cloud image has no cron daemon; a systemd timer does the same job and logs to the journal.) The files are in `lab-cleaner/`.

What it can do (`lab-cleaner/lab-cleaner-policy.json`, added to the server's instance role). The deletes are the ones the installer's destroy code makes, narrowed to the lab:
- **Read:** list tags, and describe or list EC2, load balancers, IAM roles and users, and Route 53 zones and records. Nothing that reads data in them.
- **EC2 and load balancers:** delete only what's tagged `lab-app=lab-openshift`: instances, volumes, snapshots, images, the VPC and its subnets, gateways, route tables, security groups, Elastic IPs, endpoints and load balancers. So it can't touch the reminder-light server or its network, which aren't tagged.
- **IAM:** delete roles, instance profiles and users, and their keys and policies, only when the name starts with `lab-` (the cluster's infra id). Its own role, `reminder-light-instance`, and your `sno-installer` users don't match.
- **S3:** empty and delete buckets whose name starts with `lab-`.
- **Route 53:** change records only when every name in the change contains `.lab-`, like `api.lab-12140200-ab12.<baseDomain>`. Delete a hosted zone: this one can't be narrowed, but AWS refuses to delete a zone that still has records, and the installer only picks the lab's private zone by its tags.

It runs as its own user, `lab-cleaner`, with no shell and no write access outside `/var/lib/lab-cleaner`. `install.sh` installs `lab-ctl.sh` from a commit id you give it, and `openshift-install` for the OpenShift version you give it, checked against Red Hat's published checksum. So the code that deletes things changes only when you run it again.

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
   sudo bash /tmp/lab-cleaner-install.sh $REF <OpenShift version>
   ```
   Use the version you install clusters with: `openshift-install version` shows it, like `4.21.5`. The download is a few hundred MB.

See what it did: `journalctl -u lab-cleaner --since today` on the server. Run it now: `sudo systemctl start lab-cleaner`.

- reminder-light's Terraform doesn't know about any of this. `terraform apply` leaves the extra policy alone, but if it replaces the instance, the timer is gone: run step 3 again.
- Not yet tested against a real cluster. If a teardown stops with an access-denied error, the journal names the action: run `lab-ctl.sh destroy <lab>` from CloudShell to finish it, and the policy needs that action added.
- The server is a t4g.micro with 1 GB of memory and an 8 GB disk. A teardown should fit, but that's untested too.
- Remove it: on the server `sudo systemctl disable --now lab-cleaner.timer`, and in CloudShell `aws iam delete-role-policy --role-name reminder-light-instance --policy-name lab-cleaner`.

## Lines that matter for safety
- `lab-ctl.sh up`: `openshift-install create cluster` starts billing. `aws sts get-caller-identity` shows which account first, and it refuses to run while any lab exists.
- `lab-ctl.sh up`, `tag_default_sg`: the one tag it adds by hand, on the default security group of the one VPC tagged with the new lab's id. If it finds more than one such VPC, it tags nothing.
- `lab-ctl.sh destroy`: `openshift-install destroy cluster` is the only thing that deletes. The `metadata.json` it gets tells it to delete resources carrying any of: `lab-id=<lab>`, `kubernetes.io/cluster/<infra id>=owned`, `sigs.k8s.io/cluster-api-provider-aws/cluster/<infra id>=owned`, or the cluster's `openshiftClusterID`. All four belong to that one lab. The infra id comes from the lab's own tags, and if it finds none or more than one, it stops.
- `check-leftovers.sh`: only `describe`/`list`/`get` calls. Changes nothing.
- `lab-cleaner/lab-cleaner-policy.json`: EC2 and load balancer deletes need the `lab-app=lab-openshift` tag; IAM and S3 deletes need a name starting `lab-`; Route 53 record changes need names containing `.lab-`. `route53:DeleteHostedZone` is the one delete on any resource.
- The only file `lab-ctl.sh` deletes is the temporary folder it made for `metadata.json`, after a successful destroy.
- Workflows: each is one `lab-ctl.sh` call. `id-token: write` only lets a job ask AWS for short-lived credentials. `environment: sno-lab` is what makes Lab up and Lab destroy-in wait for your approval. Inputs reach the script through environment variables, never pasted into the shell command, so an input can't run code.
- `github-actions/lab-ctl-policy.json`: list and retag resources through the Tagging API. Everything else the role does comes from the `openshift-installer` and `ci-run-keys` policies.
- Lab up: `sed -u '/[Pp]assword/d'` keeps the kubeadmin password out of the public log. The key it makes is masked, kept in the runner's temp folder, and deleted by an `if: always()` step.

## Teardown checklist
- [ ] `./lab-ctl.sh destroy <lab>` ended with "Destroyed <lab>."
- [ ] `./lab-ctl.sh check` shows no labs, and `check-leftovers.sh` shows no instances, NAT gateways, Elastic IPs, load balancers or unattached volumes (both can lag a few minutes)
- [ ] Only your base-domain zone remains in Route 53
- [ ] If destroy failed: run it again (it is safe to repeat).
- [ ] Next day, glance at AWS Cost Explorer for the session's total
