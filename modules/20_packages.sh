#!/usr/bin/env bash
set -euo pipefail

echo "Packages utilitaires"
apt-get install -y \
  git zsh vim-nox nano \
  ncdu btop htop fzf glances \
  bat lsd zoxide lolcat \
  jq unzip zip lnav \
  bind9-dnsutils \
  logrotate

echo "Depot azlux pour docker-ctop"
install -m 0755 -d /usr/share/keyrings
curl -fsSL https://azlux.fr/repo.gpg.key | gpg --batch --yes --dearmor -o /usr/share/keyrings/azlux-archive-keyring.gpg
ARCH="$(dpkg --print-architecture)"
CODENAME="$(lsb_release -cs)"
cat > /etc/apt/sources.list.d/azlux.list <<EOF
deb [arch=${ARCH} signed-by=/usr/share/keyrings/azlux-archive-keyring.gpg] http://packages.azlux.fr/debian ${CODENAME} main
EOF
apt-get update -y
apt-get install -y docker-ctop

# lazydocker + pfetch : versions epinglees + verification sha256. Avant :
# `curl .../master/... | bash` en root -> tout commit pousse sur la branche
# master de ces projets (ou un compte compromis) s'executait en root ici.
# Pour monter de version : change la version ET les sha256 (checksums.txt de
# la release GitHub).
LAZYDOCKER_VERSION="0.25.2"
case "$(dpkg --print-architecture)" in
  amd64) LD_ARCH="x86_64"; LD_SHA256="0d9dbfc26068b218e7ed84b104748cadc6e3cf733c0afd35465306fb39b9523c" ;;
  arm64) LD_ARCH="arm64";  LD_SHA256="005c38b685aaa557e7d646d83a3dadb5024340eeed8c6a2e1949eee6f530de23" ;;
  *)     LD_ARCH="" ;;
esac
if [[ -n "$LD_ARCH" ]] && ! /usr/local/bin/lazydocker --version 2>/dev/null | grep -qx "Version: ${LAZYDOCKER_VERSION}"; then
  echo "Installation lazydocker ${LAZYDOCKER_VERSION}"
  LD_TMP="$(mktemp -d)"
  LD_TGZ="lazydocker_${LAZYDOCKER_VERSION}_Linux_${LD_ARCH}.tar.gz"
  curl -fsSL -o "$LD_TMP/$LD_TGZ" \
    "https://github.com/jesseduffield/lazydocker/releases/download/v${LAZYDOCKER_VERSION}/${LD_TGZ}"
  echo "${LD_SHA256}  $LD_TMP/$LD_TGZ" | sha256sum -c --quiet -
  tar -xzf "$LD_TMP/$LD_TGZ" -C "$LD_TMP" lazydocker
  install -m 755 -o root -g root "$LD_TMP/lazydocker" /usr/local/bin/lazydocker
  rm -rf "$LD_TMP"
fi

# pfetch : petit banner system info (pas dans les repos Debian). Projet
# archive : on epingle le dernier commit + son sha256.
PFETCH_COMMIT="a906ff89680c78cec9785f3ff49ca8b272a0f96b"
PFETCH_SHA256="083f362ec91178d20a846ad6705c8f48d6fd7ae13295d4c31b537bc8a60619d3"
if ! echo "${PFETCH_SHA256}  /usr/local/bin/pfetch" | sha256sum -c --quiet - 2>/dev/null; then
  PF_TMP="$(mktemp)"
  curl -fsSL -o "$PF_TMP" \
    "https://raw.githubusercontent.com/dylanaraps/pfetch/${PFETCH_COMMIT}/pfetch"
  echo "${PFETCH_SHA256}  $PF_TMP" | sha256sum -c --quiet -
  install -m 755 -o root -g root "$PF_TMP" /usr/local/bin/pfetch
  rm -f "$PF_TMP"
fi

# bat = batcat sur Debian
command -v batcat >/dev/null 2>&1 || true
