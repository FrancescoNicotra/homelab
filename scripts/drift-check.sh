#!/usr/bin/env bash
# Compare what runs on the home server with what this repository defines.
# Read-only, no sudo: run it from the admin machine at any time.
#
#   scripts/drift-check.sh [user@host]
#
# Checks:
#   - Docker is not installed (Phase 3: every app runs in k3s);
#   - every listening socket is expected (list below, each entry names its owner);
#   - every running service is expected, and the services the repo installs are up;
#   - no unit has failed;
#   - the admin's crontab holds only the jobs listed below;
#   - Traefik answers on 443 and redirects 80 to HTTPS.
# Exit code 0 when nothing drifted, 1 otherwise.
# Portable to the bash 3.2 shipped with macOS.
set -euo pipefail

host=${1:-fra@192.168.1.253}
probe_url=https://whoami.home.francesconicotra.com

# --- Expected state ----------------------------------------------------------
# Listening sockets as "proto port scope": scope is "lo" (loopback only) or
# "net" (any other address).
expected_sockets='
tcp 22 net      hardening: sshd (LAN and VPN only, UFW)
tcp 445 net     samba: [video] share
tcp 53 net      dnsmasq: DNS for VPN clients, on the LAN address
udp 53 net      dnsmasq
udp 51820 net   wireguard: wg0
tcp 6443 net    k3s: API server
tcp 10250 net   k3s: kubelet
udp 8472 net    k3s: flannel VXLAN
tcp 9100 net    monitoring: node-exporter (host network; UFW keeps it off the LAN)
tcp 53 lo       Ubuntu: systemd-resolved stub
udp 53 lo       Ubuntu: systemd-resolved stub
tcp 6444 lo     k3s: supervisor
tcp 10010 lo    k3s: containerd streaming
tcp 10248 lo    k3s: kubelet health
tcp 10249 lo    k3s: kube-proxy metrics
tcp 10256 lo    k3s: kube-proxy health
tcp 10257 lo    k3s: controller-manager
tcp 10258 lo    k3s: cloud-controller-manager
tcp 10259 lo    k3s: scheduler
'
# Traefik's 80/443 never show up here: k3s publishes them with iptables DNAT
# rules (klipper-lb), not with a listening socket. The HTTPS probe covers them.

# Services allowed to run. Shell patterns.
expected_services='
dnsmasq.service          roles/dnsmasq
fail2ban.service         roles/hardening
k3s.service              roles/k3s
smbd.service             roles/samba
ssh.service              roles/hardening
unattended-upgrades.service roles/common
cron.service             Ubuntu (runs the CouchDB backup until Phase 5)
dbus.service             Ubuntu
fwupd.service            Ubuntu (firmware updates, on demand)
getty@*.service          Ubuntu
ModemManager.service     Ubuntu
multipathd.service       Ubuntu
packagekit.service       Ubuntu (on demand)
polkit.service           Ubuntu
rsyslog.service          Ubuntu
snapd.service            Ubuntu
systemd-*.service        Ubuntu
udisks2.service          Ubuntu
upower.service           Ubuntu
user@*.service           Ubuntu (login sessions)
wpa_supplicant.service   Ubuntu
'

# Units the repository installs that must be active (running or exited).
required_units='
k3s.service              roles/k3s
wg-quick@wg0.service     roles/wireguard
dnsmasq.service          roles/dnsmasq
smbd.service             roles/samba
fail2ban.service         roles/hardening
duckdns.timer            roles/duckdns
cpu-performance.service  roles/common
'

# The admin's crontab (root's needs sudo: decommission-phase3.yml cleans it).
# Empty since Phase 5: backups run in the cluster (backup/restic-backup).
expected_cron='
'

# --- Collect (one SSH session) -----------------------------------------------
state=$(ssh -o BatchMode=yes "$host" bash -s <<'REMOTE'
echo "## docker"
command -v docker || true
snap list 2>/dev/null | awk 'NR > 1 && $1 == "docker"'
dpkg-query -W -f='${db:Status-Abbrev} ${Package}\n' 'docker*' containerd runc 2>/dev/null | awk '$1 == "ii"'
echo "## sockets"
# The owner is visible only for the admin's own processes (no sudo).
ss -Htlnup | while read -r proto _ _ _ local _ users; do
  pid=$(printf '%s' "$users" | sed -n 's/.*pid=\([0-9]*\).*/\1/p')
  cmd=""
  [ -n "$pid" ] && cmd=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null | cut -c1-120)
  printf '%s %s %s\n' "$proto" "$local" "$cmd"
done
echo "## running"
systemctl list-units --type=service --state=running --no-legend --plain | awk '{print $1}'
echo "## failed"
systemctl list-units --failed --no-legend --plain | awk '{print $1}'
echo "## active"
for u in k3s.service wg-quick@wg0.service dnsmasq.service smbd.service fail2ban.service duckdns.timer cpu-performance.service; do
  printf '%s %s %s\n' "$u" "$(systemctl is-enabled "$u" 2>/dev/null || true)" "$(systemctl show -p ActiveState --value "$u")"
done
echo "## cron"
crontab -l 2>/dev/null | grep -Ev '^[[:space:]]*(#|$)' || true
REMOTE
)

section() { printf '%s\n' "$state" | awk -v s="## $1" '$0 == s {on = 1; next} /^## / {on = 0} on'; }

drift=0
report() { printf 'DRIFT  %s\n' "$1"; drift=1; }
ok() { printf 'ok     %s\n' "$1"; }

# --- Compare -----------------------------------------------------------------
docker=$(section docker)
if [ -n "$docker" ]; then report "Docker is still installed: $(printf '%s' "$docker" | tr '\n' ' ')"; else ok "Docker not installed"; fi

sockets_ok=1
while read -r proto local cmd; do
  [ -n "$proto" ] || continue
  port=${local##*:}
  addr=${local%:*}
  case $addr in
    127.*|'[::1]') scope=lo ;;
    *) scope=net ;;
  esac
  if printf '%s\n' "$expected_sockets" | awk -v p="$proto" -v n="$port" -v s="$scope" \
       '$1 == p && $2 == n && $3 == s {found = 1} END {exit !found}'; then
    continue
  fi
  # The admin's editor (VS Code Remote) listens on a random loopback port while connected.
  if [ "$scope" = lo ] && printf '%s' "$cmd" | grep -q '/\.vscode-server/'; then
    continue
  fi
  report "unexpected socket: $proto $local ${cmd:-(owner not visible without sudo)}"
  sockets_ok=0
done <<EOF
$(section sockets)
EOF
[ "$sockets_ok" = 1 ] && ok "listening sockets match the repository"

services_ok=1
while read -r unit; do
  [ -n "$unit" ] || continue
  matched=0
  while read -r pattern _; do
    [ -n "$pattern" ] || continue
    # shellcheck disable=SC2254 # the pattern is meant to glob
    case $unit in $pattern) matched=1; break ;; esac
  done <<EOF
$expected_services
EOF
  if [ "$matched" = 0 ]; then report "unexpected running service: $unit"; services_ok=0; fi
done <<EOF
$(section running)
EOF
[ "$services_ok" = 1 ] && ok "running services match the repository"

failed=$(section failed)
if [ -n "$failed" ]; then report "failed units: $(printf '%s' "$failed" | tr '\n' ' ')"; else ok "no failed units"; fi

active_ok=1
while read -r unit enabled active; do
  [ -n "$unit" ] || continue
  if [ "$enabled" != enabled ] || [ "$active" != active ]; then
    report "$unit is $enabled/$active, expected enabled/active"
    active_ok=0
  fi
done <<EOF
$(section active)
EOF
[ "$active_ok" = 1 ] && ok "units installed by the repository are enabled and active"

cron_ok=1
while read -r line; do
  [ -n "$line" ] || continue
  known=0
  while read -r needle _; do
    [ -n "$needle" ] || continue
    case $line in *"$needle"*) known=1 ;; esac
  done <<EOF
$expected_cron
EOF
  if [ "$known" = 0 ]; then report "unexpected cron job: $line"; cron_ok=0; fi
done <<EOF
$(section cron)
EOF
[ "$cron_ok" = 1 ] && ok "crontab matches the repository"

# Traefik: HTTPS on 443 (whoami sits behind Authelia: 302), HTTP 80 redirects.
https=$(curl -s -o /dev/null -m 10 -w '%{http_code}' "$probe_url" || true)
if [ "$https" = 302 ] || [ "$https" = 200 ]; then ok "Traefik answers on 443 ($https)"; else report "Traefik on 443 answered '$https'"; fi
http=$(curl -s -o /dev/null -m 10 -w '%{http_code} %{redirect_url}' "${probe_url/https:/http:}" || true)
case $http in
  30[178]\ https://*) ok "port 80 redirects to HTTPS" ;;
  *) report "port 80 answered '$http', expected a redirect to HTTPS" ;;
esac

exit "$drift"
