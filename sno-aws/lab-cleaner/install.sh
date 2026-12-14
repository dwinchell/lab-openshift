#!/usr/bin/env bash
# Installs the lab cleaner: every 15 minutes, systemd runs "lab-ctl.sh destroy --expired"
# as the unprivileged user lab-cleaner. Run it as root on the server, with the full id
# of the commit to install, so the code that can delete things never changes by itself:
#   sudo bash install.sh <40-character commit id>
# Running it again with a newer commit updates it.
set -euo pipefail

REF=${1:-}
[[ "$REF" =~ ^[0-9a-f]{40}$ ]] || { echo "Give the full 40-character commit id." >&2; exit 1; }
RAW=https://raw.githubusercontent.com/dwinchell/lab-openshift/$REF/sno-aws

dnf install -y awscli2 jq
id lab-cleaner >/dev/null 2>&1 ||
  useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin lab-cleaner

curl -fsSL "$RAW/lab-ctl.sh" -o /usr/local/bin/lab-ctl.sh
chmod 755 /usr/local/bin/lab-ctl.sh
curl -fsSL "$RAW/lab-cleaner/lab-cleaner.service" -o /etc/systemd/system/lab-cleaner.service
curl -fsSL "$RAW/lab-cleaner/lab-cleaner.timer" -o /etc/systemd/system/lab-cleaner.timer
restorecon /usr/local/bin/lab-ctl.sh /etc/systemd/system/lab-cleaner.service /etc/systemd/system/lab-cleaner.timer

systemctl daemon-reload
systemctl enable --now lab-cleaner.timer
echo "Installed lab-ctl.sh from commit $REF."
systemctl list-timers lab-cleaner.timer --no-pager
