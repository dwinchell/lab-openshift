# Alertmanager email alerts: lab test

For the personal SNO lab only (cluster setup is in [`..`](../README.md)). Nothing here has been run against a cluster yet.
Checked on 2026-12-11 without Kubernetes, by running the Alertmanager v0.35.1 and Mailpit v1.34.1 binaries
locally with this config: `amtool check-config` passed, test 1 gave the expected DNS failure, and test 2
delivered both test emails to Mailpit. The manifests and `oc` commands haven't run anywhere yet.

Red Hat's procedure for this (replacing `alertmanager.yaml` in the `alertmanager-main` secret):
[Configuring alert routing for default platform alerts](https://docs.redhat.com/en/documentation/monitoring_stack_for_red_hat_openshift/4.22/configure-monitoring_configuring_alert_routing_default_platform_alerts).

Files:
- `alertmanager-test.yaml`: full Alertmanager config (email-critical, email-warning, null routes, default inhibit rules).
- `mailpit.yaml`: namespace, Deployment, Service for Mailpit (MailHog's maintained replacement).
- `mailpit-route.yaml`: optional public URL for the Mailpit UI, with no login.

Shortcuts used below:
```
AM='oc -n openshift-monitoring exec alertmanager-main-0 -c alertmanager --'
AMURL=--alertmanager.url=http://localhost:9093
```

## 0. Back up the current config
```
oc -n openshift-monitoring get secret alertmanager-main --template='{{ index .data "alertmanager.yaml" }}' | base64 -d > alertmanager.original.yaml
```

## 1. Sanity test: a mail server that doesn't exist
Apply (OpenShift docs' replace command, with the file mapped to the `alertmanager.yaml` key):
```
oc -n openshift-monitoring create secret generic alertmanager-main \
  --from-file=alertmanager.yaml=alertmanager-test.yaml --dry-run=client -o yaml \
  | oc -n openshift-monitoring replace secret -f -
```
Wait about a minute, then check it loaded:
```
$AM amtool config show $AMURL | grep smtp_smarthost      # expect smtp.invalid:587
```
Fire a test alert (it expires by itself after 5 minutes):
```
$AM amtool alert add EmailTest severity=critical namespace=email-test \
  --annotation='summary="Lab email test"' $AMURL
```
After ~30 s (group_wait), look for the failure:
```
oc -n openshift-monitoring logs alertmanager-main-0 -c alertmanager | grep -E 'Notify (attempt|for alerts) failed'
```
Expected: `err="establish connection to server: dial tcp: lookup smtp.invalid ... no such host"`.
Later you'll also see `alertmanager_notifications_failed_total{integration="email"}` rise in
Observe > Metrics, and the `AlertmanagerFailedToSendAlerts` alert.

## 2. Real delivery to Mailpit
```
oc apply -f mailpit.yaml
oc -n mailpit rollout status deploy/mailpit
sed -i 's#^  smtp_smarthost: .*#  smtp_smarthost: mailpit.mailpit.svc:1025#' alertmanager-test.yaml
```
Re-run the apply command from step 1, confirm `amtool config show` now shows `mailpit.mailpit.svc:1025`,
then fire the same test alert, plus a warning one to check the second route:
```
$AM amtool alert add EmailTestWarn severity=warning namespace=email-test2 $AMURL
```
See the mail (UI at http://localhost:8025, or the API):
```
oc -n mailpit port-forward svc/mailpit 8025:8025
curl -s localhost:8025/api/v1/messages | jq -r '.messages[] | "\(.To[0].Address) | \(.Subject)"'
```
Expected:
```
oncall@example.com | [FIRING:1] EmailTest email-test (critical)
team@example.com | [FIRING:1] EmailTestWarn email-test2 (warning)
```
Optional public UI: `oc apply -f mailpit-route.yaml` and `oc -n mailpit get route mailpit`.
Delete the route when done; it has no login.

## 3. Revert
```
oc -n openshift-monitoring create secret generic alertmanager-main \
  --from-file=alertmanager.yaml=alertmanager.original.yaml --dry-run=client -o yaml \
  | oc -n openshift-monitoring replace secret -f -
oc delete namespace mailpit
```
Then `$AM amtool config show $AMURL` should list the default receivers (Default, Watchdog, Critical) again.
The `sed` in step 2 edits your working copy of `alertmanager-test.yaml`; `git checkout -- alertmanager-test.yaml`
puts it back.

## If `amtool` isn't in the pod
Alertmanager listens on localhost:9093 inside the pod, so port-forward and post the alert yourself:
```
oc -n openshift-monitoring port-forward alertmanager-main-0 9093:9093
curl -s -XPOST localhost:9093/api/v2/alerts -H 'Content-Type: application/json' \
  -d '[{"labels":{"alertname":"EmailTest","severity":"critical","namespace":"email-test"}}]'
```

## Notes
- `example.com` addresses are placeholders. Mailpit accepts any address and sends nothing onward.
- For a real mail server later: `smtp_require_tls: true` and `smtp_auth_username` plus
  `smtp_auth_password_file` (mounted from a secret listed in the cluster-monitoring-config `secrets:`),
  never a password in the YAML.
- Mailpit's image has no USER line; OpenShift runs it as a random non-root UID under restricted-v2,
  which it handles fine (tested locally as UID 1000680000). Mail lives on an emptyDir and is lost on restart.
- Image is pulled anonymously from Docker Hub; one pull is well under its rate limit.
- `alertmanager.original.yaml` (step 0) is your cluster's real config; `.gitignore` keeps it out of git.
