#!/usr/bin/env bash
set -euo pipefail

# Fallback quand le module tourne standalone (sans bootstrap.sh qui exporte ROOT_DIR).
ROOT_DIR="${ROOT_DIR:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

# Fallback standalone : SSH_PORT vient normalement de bootstrap.sh, mais quand
# on relance ce module a la main (post-bootstrap, pour fix UFW), il n'est pas
# en env. On le lit alors depuis sshd -T (config effective, prend en compte
# tous les drop-ins). Last resort: 22.
if [[ -z "${SSH_PORT:-}" ]]; then
  # awk lit toute la sortie (pas d'exit) : un exit precoce fait recevoir
  # SIGPIPE a sshd, et avec pipefail le module s'arretait sans message.
  SSH_PORT="$(sshd -T 2>/dev/null | awk 'tolower($1) == "port" && !p { print $2; p = 1 }' || true)"
  SSH_PORT="${SSH_PORT:-22}"
fi
# WEB_FIREWALL_ENABLED + DOCKER_ENABLED ont deja leur defaults dans les
# expressions ${VAR:-X} plus bas, pas besoin d'init explicite.

echo "UFW + regles minimales (SSH $SSH_PORT, HTTP/HTTPS)"
apt-get install -y ufw nftables

# ufw-init charge after*.rules AVANT user*.rules : un hook
# `-A DOCKER-USER -j ufw-user-forward` (pose par ce module) reference une
# chaine qui n'existe pas encore -> iptables-restore rejette tout le fichier
# et ufw.service passe en failed. On declare donc la chaine dans after*.rules
# (user*.rules la re-declare et la remplit ensuite).
# Appele AVANT toute commande ufw : quand UFW est actif, `ufw default` /
# `ufw allow` rechargent deja le firewall et echoueraient (set -e).
fix_ufw_after_rules() {
  local f
  for f in /etc/ufw/after.rules /etc/ufw/after6.rules; do
    [[ -f "$f" ]] && grep -q "DOCKER-USER" "$f" || continue
    if ! grep -q '^:ufw-user-forward ' "$f"; then
      sed -i '0,/^\*filter$/s//*filter\n:ufw-user-forward - [0:0]/' "$f"
    fi
    chown root:root "$f"; chmod 640 "$f"
  done
}
fix_ufw_after_rules

# Idempotent : on ne reset PAS si UFW tourne deja. 'ufw --force reset' vide
# toutes les regles avant de re-appliquer -> fenetre d'exposition pendant le
# re-bootstrap d'un host vivant. Les commandes 'ufw default' et 'ufw allow'
# sont elles-memes idempotentes, donc inutile de reset systematiquement.
# Pour reset volontairement, lance manuellement 'sudo ufw reset' avant.
if ! ufw status 2>/dev/null | grep -q 'Status: active'; then
  ufw --force reset
fi
ufw default deny incoming
ufw default allow outgoing

ufw allow "${SSH_PORT}/tcp"
# WEB_FIREWALL_ENABLED gate l'ouverture des ports HTTP/HTTPS independamment
# de WEB_ENABLED (qui pilote l'install de nginx). Permet d'avoir un nginx
# pre-existant accessible sans laisser le framework le reinstaller. Fallback
# sur WEB_ENABLED pour la compat avec les bootstraps deja faits.
if [[ "${WEB_FIREWALL_ENABLED:-${WEB_ENABLED:-1}}" -eq 1 ]]; then
  ufw allow 80/tcp
  ufw allow 443/tcp
fi

if [[ "${DOCKER_ENABLED:-0}" -eq 1 ]]; then
  # ATTENTION : les regles DOCKER-USER ci-dessous n'empechent PAS Docker de
  # contourner UFW. ufw-user-forward ne contient que les regles `ufw route`
  # (aucune ici) : un paquet vers un port publie y passe sans match, puis
  # RETURN -> la chaine DOCKER l'accepte. La vraie protection est le bind par
  # defaut sur 127.0.0.1 ("ip" dans /etc/docker/daemon.json, module
  # 40_docker.sh) : un port Docker n'est expose que s'il est publie
  # explicitement sur 0.0.0.0 / [::]. On garde le hook DOCKER-USER pour
  # pouvoir ajouter des `ufw route` si besoin.
  echo "UFW + Docker (hook DOCKER-USER ; exposition controlee par daemon.json)"
  sed -i -E 's/^DEFAULT_FORWARD_POLICY=.*/DEFAULT_FORWARD_POLICY="DROP"/' /etc/default/ufw

  # Le hook a besoin de la declaration de ufw-user-forward : ajoutee par
  # fix_ufw_after_rules juste apres ce bloc.
  for f in /etc/ufw/after.rules /etc/ufw/after6.rules; do
    [[ -f "$f" ]] || continue
    if ! grep -q "DOCKER-USER" "$f"; then
      awk '
        BEGIN{added=0}
        /^COMMIT/ && !added {
          print ":DOCKER-USER - [0:0]"
          print "-A DOCKER-USER -j ufw-user-forward"
          print "-A DOCKER-USER -j RETURN"
          added=1
        }
        {print}
      ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    fi
  done
fi

fix_ufw_after_rules

# enable (ou reload si deja actif) APRES le patch d'after*.rules. Pas de
# `|| true` : un echec de chargement doit faire echouer le module, sinon le
# firewall reste a moitie charge sans que personne ne le voie.
ufw --force enable
ufw reload
systemctl is-active --quiet ufw || systemctl restart ufw

# --- CrowdSec : detection + bouncer nftables ----------------------------------

echo "CrowdSec (repo + engine)"

if ! command -v cscli >/dev/null 2>&1; then
  curl -fsSL https://install.crowdsec.net | sh
fi
apt-get install -y crowdsec

# Demarre le LAPI avant tout pour que le postinst du bouncer et les enrollments
# puissent s'y connecter.
systemctl enable --now crowdsec
for i in $(seq 1 30); do
  cscli lapi status >/dev/null 2>&1 && break
  sleep 1
done

echo "CrowdSec collections"
cscli collections install crowdsecurity/linux --force
cscli collections install crowdsecurity/sshd --force
cscli collections install crowdsecurity/linux-lpe --force 2>/dev/null || true

if [[ "${WEB_ENABLED:-1}" -eq 1 ]]; then
  cscli collections install crowdsecurity/nginx --force
  cscli collections install crowdsecurity/base-http-scenarios --force
  cscli collections install crowdsecurity/http-cve --force

  # Whitelists custom (parsers s02-enrich) : evitent que du trafic legitime
  # fasse ban l'utilisateur (4xx UI Immich / WebDAV NC, volume de sync NC...).
  # Copie en glob : ajouter un .yaml dans config/crowdsec/whitelists/ suffit
  # a le deployer au prochain run du module.
  install -d -m 755 /etc/crowdsec/parsers/s02-enrich
  for wl in "$ROOT_DIR"/config/crowdsec/whitelists/*.yaml; do
    [ -e "$wl" ] || continue
    # install (pas cp -a) : une whitelist modifiable par le VPS_USER
    # permettrait de desactiver CrowdSec -> root:root.
    install -m 644 -o root -g root "$wl" "/etc/crowdsec/parsers/s02-enrich/$(basename "$wl")"
  done
fi

# Enrollment sur app.crowdsec.net si cle fournie
if [[ -n "${CROWDSEC_ENROLL_KEY:-}" ]]; then
  echo "CrowdSec: enrollment console"
  cscli console enroll -e context "${CROWDSEC_ENROLL_KEY}" --name "$(hostname -s)" 2>&1 || {
    echo "AVERTISSEMENT: enrollment echoue (cle invalide ou deja utilisee). Tu peux le faire a la main: cscli console enroll <cle>"
  }
else
  echo "Pas de CROWDSEC_ENROLL_KEY dans /infra/vps, CrowdSec tourne en standalone."
  echo "Pour enroller plus tard: cscli console enroll <cle> (cle dispo sur https://app.crowdsec.net)"
fi

systemctl reload crowdsec

echo "CrowdSec bouncer (nftables)"
apt-get install -y crowdsec-firewall-bouncer-nftables

# Safety net: si le postinst n'a pas ecrit l'API key (race avec le LAPI qui
# demarrait), on la regenere nous-memes.
BOUNCER_CONF="/etc/crowdsec/bouncers/crowdsec-firewall-bouncer.yaml"
BOUNCER_NAME="cs-firewall-bouncer"
if [[ -f "$BOUNCER_CONF" ]] && ! grep -qE '^api_key:\s+[A-Za-z0-9]' "$BOUNCER_CONF"; then
  echo "Registration manuelle du bouncer..."
  cscli bouncers delete "$BOUNCER_NAME" 2>/dev/null || true
  API_KEY="$(cscli bouncers add "$BOUNCER_NAME" -o raw)"
  sed -i "s|^api_key:.*|api_key: ${API_KEY}|" "$BOUNCER_CONF"
fi

systemctl enable --now crowdsec-firewall-bouncer
systemctl restart crowdsec-firewall-bouncer

if ! systemctl is-active --quiet crowdsec-firewall-bouncer; then
  echo "ERREUR: crowdsec-firewall-bouncer.service n'a pas demarre. Diagnostic:"
  systemctl status crowdsec-firewall-bouncer.service --no-pager || true
  journalctl -xeu crowdsec-firewall-bouncer.service --no-pager -n 50 || true
fi
