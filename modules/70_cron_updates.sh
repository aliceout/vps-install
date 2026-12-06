#!/usr/bin/env bash
set -euo pipefail

echo "Cron: apt update + apt upgrade quotidiens (vrai upgrade)"
apt-get install -y cron
systemctl enable --now cron

install -d /usr/local/sbin
cat > /usr/local/sbin/apt-daily-update.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exec 9>/var/lock/apt-daily.lock
flock -n 9 || exit 0
export DEBIAN_FRONTEND=noninteractive
nice -n 10 ionice -c2 -n7 apt-get update -y
EOF

cat > /usr/local/sbin/apt-daily-upgrade.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
exec 9>/var/lock/apt-daily.lock
flock -n 9 || exit 0
export DEBIAN_FRONTEND=noninteractive
nice -n 10 ionice -c2 -n7 apt-get upgrade -y
nice -n 10 ionice -c2 -n7 apt-get autoremove -y
EOF

# Reboot automatique quand un paquet l'exige (noyau, libc, systemd...).
# Sans ca les upgrades installent les nouveaux noyaux mais le VPS continue de
# tourner indefiniment sur l'ancien, non patche (vu : 136 jours, 10 versions
# de retard). Le fichier /var/run/reboot-required est pose par les postinst.
#   - shutdown -r +2 plutot que reboot immediat : le script rend la main
#     tout de suite -> hc-run peut pinger Healthchecks avant l'arret.
#   - flock sur le lock apt : jamais de reboot pendant un upgrade.
#   - opt-out : touch /etc/vps-install/no-auto-reboot
cat > /usr/local/sbin/reboot-if-required.sh <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -e /etc/vps-install/no-auto-reboot ]]; then
  echo "$(date -Is) auto-reboot desactive (/etc/vps-install/no-auto-reboot)"
  exit 0
fi
if [[ ! -e /var/run/reboot-required ]]; then
  exit 0
fi
exec 9>/var/lock/apt-daily.lock
flock -w 1800 9 || { echo "$(date -Is) lock apt toujours pris, reboot reporte"; exit 0; }
pkgs="$(tr '\n' ' ' < /var/run/reboot-required.pkgs 2>/dev/null || true)"
echo "$(date -Is) reboot requis (${pkgs:-?}), reboot dans 2 min"
shutdown -r +2 "vps-install: reboot automatique (mises a jour)"
EOF

chmod +x /usr/local/sbin/apt-daily-update.sh /usr/local/sbin/apt-daily-upgrade.sh \
         /usr/local/sbin/reboot-if-required.sh
install -d -m 755 /etc/vps-install

rm -f /etc/cron.d/apt-daily /etc/cron.d/certbot-dns
# Cleanup ancien nom (rename vps-bootstrap -> bootstrap, tourne sur VPS + Server)
rm -f /etc/cron.d/vps-bootstrap

# (Tous les jours) 03:17 update, 03:27 upgrade
cat > /etc/cron.d/bootstrap <<'EOF'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

17 3 * * * root /usr/local/sbin/apt-daily-update.sh >> /var/log/apt-daily.log 2>&1
27 3 * * * root /usr/local/sbin/apt-daily-upgrade.sh >> /var/log/apt-daily.log 2>&1

# 04:40 : reboot si un paquet l'exige. Apres apt (03:27), docker-prune (04:00)
# et certbot (04:12) ; avant AIDE (05:15) et loin des backups (xx:15 toutes les 6h).
40 4 * * * root /usr/local/sbin/hc-run auto-reboot /usr/local/sbin/reboot-if-required.sh >> /var/log/apt-daily.log 2>&1

# Certbot DNS (si installe)
12 4 * * * root test -x /usr/local/sbin/certbot-dns && /usr/local/sbin/certbot-dns >> /var/log/cron/certbot-dns.log 2>&1

# CrowdSec: refresh des collections/scenarios/parsers depuis le hub (hebdo)
42 4 * * 0 root test -x /usr/bin/cscli && /usr/bin/cscli hub update && /usr/bin/cscli hub upgrade >> /var/log/cron/crowdsec-hub.log 2>&1
EOF

hc-provision auto-reboot "40 4 * * *" 86400 || true
