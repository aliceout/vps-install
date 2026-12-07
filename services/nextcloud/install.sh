#!/usr/bin/env bash
# Nextcloud AIO : mastercontainer (docker compose), vhosts nginx et snapshot
# nocturne des volumes AIO.
#
# Recu en env: ACTION, SERVICE_NAME, SERVICE_DIR, SECRETS_FILE, VPS_USER
#
# Le mastercontainer cree et gere les autres conteneurs AIO (apache, nextcloud,
# database, ...) : ce script n'y touche jamais directement. Leurs donnees sont
# dans des volumes nommes nextcloud_aio_* (impose par AIO), sauf les fichiers
# des utilisateurs (NEXTCLOUD_DATADIR, bind mount).
#
# Cles attendues dans Infisical CLOUD sous /services/nextcloud/ :
#   - ADDRESS=cloud.alyss.cc        Nextcloud
#   - AIO_ADDRESS=<sous-domaine>    interface AIO, sous le meme DOMAIN
#   - DOMAIN=alyss.cc               apex du cert wildcard (commun aux 2 vhosts)
#   - PORT=11000                    APACHE_PORT de l'AIO
#   - AIO_PORT=8087                 port local de l'interface AIO
#   - NEXTCLOUD_DATADIR             fichiers des utilisateurs (ex: /media/pi/data/cloud)
#   - DNS_PROVIDER, DNS_TOKEN_NAME
#
# Changer AIO_ADDRESS : ouvrir l'interface AIO sur la nouvelle adresse et y
# cliquer "Start/Update containers" -> AIO enregistre AIO_URL depuis l'URL de
# la requete, et le lien "interface AIO" de Nextcloud suit.

set -euo pipefail

ROOT_DIR="$(cd "${SERVICE_DIR}/../.." && pwd)"
COMPOSE="docker compose -f ${SERVICE_DIR}/docker-compose.yml -p ${SERVICE_NAME} --env-file ${SECRETS_FILE}"
MASTER="nextcloud-aio-mastercontainer"

SNAPSHOT_ENV="/etc/server-backup/nextcloud-snapshot.env"
SNAPSHOT_CRON="/etc/cron.d/nextcloud-snapshot"
SNAPSHOT_BIN="/usr/local/sbin/nextcloud-snapshot"

load_secrets() {
  if [[ ! -s "$SECRETS_FILE" ]]; then
    echo "ERREUR: $SECRETS_FILE absent. Verifie /services/${SERVICE_NAME}/ dans Infisical cloud."
    exit 1
  fi
  # shellcheck disable=SC1090
  source "$SECRETS_FILE"
  : "${ADDRESS:?ADDRESS manquant dans Infisical}"
  : "${AIO_ADDRESS:?AIO_ADDRESS manquant dans Infisical}"
  : "${DOMAIN:?DOMAIN manquant dans Infisical}"
  : "${PORT:?PORT manquant dans Infisical}"
  : "${AIO_PORT:?AIO_PORT manquant dans Infisical}"
  : "${NEXTCLOUD_DATADIR:?NEXTCLOUD_DATADIR manquant dans Infisical}"

  # Un seul cert par service (DOMAIN) : les deux vhosts doivent en dependre.
  local a
  for a in "$ADDRESS" "$AIO_ADDRESS"; do
    if [[ "$a" != "$DOMAIN" && "$a" != *".${DOMAIN}" ]]; then
      echo "ERREUR: $a n'est pas sous DOMAIN=${DOMAIN} (un seul cert par service)."
      exit 1
    fi
  done
}

# NEXTCLOUD_DATADIR ne doit jamais changer apres la premiere installation
# (doc AIO) : on refuse si le mastercontainer en place a une autre valeur.
check_datadir() {
  local current
  current="$(docker inspect "$MASTER" \
    --format '{{range .Config.Env}}{{println .}}{{end}}' 2>/dev/null \
    | awk -F= '/^NEXTCLOUD_DATADIR=/ {print $2}')" || true
  if [[ -n "$current" && "$current" != "$NEXTCLOUD_DATADIR" ]]; then
    echo "ERREUR: NEXTCLOUD_DATADIR differe du conteneur en place."
    echo "  en place  : $current"
    echo "  Infisical : $NEXTCLOUD_DATADIR"
    echo "AIO ne supporte pas ce changement apres installation. Corrige Infisical."
    exit 1
  fi
  if [[ ! -d "$NEXTCLOUD_DATADIR" ]]; then
    echo "ERREUR: NEXTCLOUD_DATADIR=$NEXTCLOUD_DATADIR introuvable (disque monte ?)."
    exit 1
  fi
}

install_snapshot() {
  install -d -m 755 /etc/server-backup /usr/local/sbin
  chmod +x "$ROOT_DIR/scripts/nextcloud-snapshot.sh"
  ln -sf "$ROOT_DIR/scripts/nextcloud-snapshot.sh" "$SNAPSHOT_BIN"

  # Install-if-absent : preserve les reglages locaux.
  if [[ ! -f "$SNAPSHOT_ENV" ]]; then
    install -m 644 -o root -g root "$SERVICE_DIR/snapshot.env" "$SNAPSHOT_ENV"
  fi

  # 03:30, avant backup-borg (04:00, service backup) qui sauvegarde les volumes.
  cat > "$SNAPSHOT_CRON" <<'EOF'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Quotidien 03:30 - snapshot Nextcloud AIO (stop + tar des volumes + start),
# avant backup-borg (04:00).
30 3 * * * root /usr/local/sbin/hc-run nextcloud-snapshot /usr/local/sbin/nextcloud-snapshot
EOF
  chmod 644 "$SNAPSHOT_CRON"
}

case "$ACTION" in
  install|update)
    load_secrets
    check_datadir
    install_snapshot

    cd "$SERVICE_DIR"
    $COMPOSE pull
    $COMPOSE up -d

    echo
    echo "=== ${SERVICE_NAME} demarre ==="
    echo "Nextcloud     : https://${ADDRESS}/"
    echo "Interface AIO : https://${AIO_ADDRESS}/ (127.0.0.1:${AIO_PORT})"
    echo "Snapshot      : ${SNAPSHOT_CRON} (03:30), config ${SNAPSHOT_ENV}"
    echo "Les conteneurs AIO se mettent a jour depuis l'interface AIO, pas ici."
    ;;

  remove)
    # Arrete seulement le mastercontainer. Pas de -v : le volume
    # nextcloud_aio_mastercontainer contient toute la config AIO.
    cd "$SERVICE_DIR"
    $COMPOSE down 2>/dev/null || true
    rm -f "$SNAPSHOT_CRON" "$SNAPSHOT_BIN"
    echo "Mastercontainer arrete, snapshot desactive."
    echo "Les conteneurs nextcloud-aio-* et les volumes nextcloud_aio_* ne sont PAS touches."
    ;;

  status)
    echo "=== nextcloud (AIO) ==="
    docker ps -a --filter "name=nextcloud-aio" --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}' 2>/dev/null || true
    echo
    echo "=== Dernier snapshot ==="
    tail -5 /var/log/server-backup/nextcloud-snapshot.log 2>/dev/null || echo "(pas de log)"
    ;;

  *)
    echo "Action inconnue: $ACTION"
    exit 1
    ;;
esac
