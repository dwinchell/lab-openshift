#!/usr/bin/env bash
# Installs the lab cleaner: every 15 minutes, systemd runs "lab-ctl.sh destroy --expired"
# as the unprivileged user lab-cleaner. Run it as root on the server, with the full id
# of the commit to install, so the code that can delete things never changes by itself,
# and the OpenShift version whose openshift-install tears clusters down (use the one you install with):
#   sudo bash install.sh <40-character commit id> <OpenShift version, e.g. 4.21.5>
# Running it again with a newer commit or version updates it.
set -euo pipefail

REF=${1:-}
OCP=${2:-}
[[ "$REF" =~ ^[0-9a-f]{40}$ ]] || { echo "Give the full 40-character commit id." >&2; exit 1; }
[[ "$OCP" =~ ^4\.[0-9]+\.[0-9]+$ ]] || { echo "Give the OpenShift version, like 4.21.5." >&2; exit 1; }
RAW=https://raw.githubusercontent.com/dwinchell/lab-openshift/$REF/sno-aws
MIRROR=https://mirror.openshift.com/pub/openshift-v4/$(uname -m)/clients/ocp/$OCP
TARBALL=openshift-install-linux-$OCP.tar.gz

dnf install -y awscli2 jq
id lab-cleaner >/dev/null 2>&1 ||
  useradd --system --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin lab-cleaner

# openshift-install, checked against Red Hat's published checksum. Skipped if this version is already there.
if [ "$(/usr/local/bin/openshift-install version 2>/dev/null | head -1)" != "openshift-install $OCP" ]; then
  work=$(mktemp -d /var/tmp/openshift-install.XXXXXX)
  curl -fsSL "$MIRROR/$TARBALL" -o "$work/$TARBALL"
  curl -fsSL "$MIRROR/sha256sum.txt" -o "$work/sha256sum.txt"
  (cd "$work" && grep " $TARBALL\$" sha256sum.txt | sha256sum -c -)
  tar -xzf "$work/$TARBALL" -C "$work" openshift-install
  install -m 755 "$work/openshift-install" /usr/local/bin/openshift-install
  rm -rf -- "$work"
fi

curl -fsSL "$RAW/lab-ctl.sh" -o /usr/local/bin/lab-ctl.sh
chmod 755 /usr/local/bin/lab-ctl.sh
curl -fsSL "$RAW/lab-cleaner/lab-cleaner.service" -o /etc/systemd/system/lab-cleaner.service
curl -fsSL "$RAW/lab-cleaner/lab-cleaner.timer" -o /etc/systemd/system/lab-cleaner.timer
restorecon /usr/local/bin/lab-ctl.sh /usr/local/bin/openshift-install \
  /etc/systemd/system/lab-cleaner.service /etc/systemd/system/lab-cleaner.timer

systemctl daemon-reload
systemctl enable --now lab-cleaner.timer
echo "Installed lab-ctl.sh from commit $REF and openshift-install $OCP."
systemctl list-timers lab-cleaner.timer --no-pager
