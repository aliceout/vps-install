# Securite du VPS

Le bootstrap met en place une stack de defense en profondeur. Rien a gerer au quotidien : tout se met a jour tout seul. Ce doc explique **ce qui tourne, comment verifier que c'est actif, et quoi faire si tu te bannis toi-meme par accident**.

## Les couches

```
Internet
   |
   v
[CAA DNS] (manuel)             seul Let's Encrypt peut emettre des certs pour tes domaines
   |
   v
[UFW]                          pare-feu, deny par defaut
   |                           allow uniquement : SSH (port custom) + 80/443
   v
[nftables + CrowdSec bouncer]  drop des IPs bannies par CrowdSec
   |
   v
[nginx / sshd]                 les services ecoutent
   |                           nginx a HSTS + headers durcis (security.conf)
   |                           containers Docker : bind 127.0.0.1 par defaut
   |                           (Docker contourne UFW, cf "Docker et UFW")
   v
[CrowdSec]                     scan les logs et decide qui bannir
   |
   v
[Kernel hardening]             sysctl anti-spoofing, anti-flood, masquage infos
   |
   v
[Audit: AIDE / lynis]          integrite fichiers + audit, logs + digest Telegram
```

## Ce qui tourne sans intervention

| Automatisme | Frequence | Quoi |
|---|---|---|
| Scan logs SSH/nginx | temps reel | CrowdSec lit `/var/log/auth.log` + logs nginx, detecte brute-force / scans / CVE |
| Blocklists communautaires | toutes les 2h | CrowdSec tire les IPs bannies par la communaute et par ses partenaires (si enrolle) |
| Refresh CrowdSec hub | dimanche 04:42 | `cscli hub update && cscli hub upgrade` - maj des scenarios et parsers |
| Apt update/upgrade | tous les jours 03:17 | `apt-get update` puis `apt-get upgrade -y` |
| Reboot si requis | tous les jours 04:40 | si `/var/run/reboot-required` (nouveau noyau, libc...) -> reboot. Opt-out : `touch /etc/vps-install/no-auto-reboot` |
| Renouvellement certs | quotidien via certbot.timer | Let's Encrypt |
| DNS auto-sync (A) | toutes les heures | records A Infomaniak alignes sur l'IP publique |
| AIDE | quotidien 05:15 | integrite des fichiers vs baseline -> `/var/log/audit/aide.log` (baseline regeneree le dimanche 06:30) |
| lynis | dimanche 05:45 | audit complet -> `/var/log/audit/lynis.log` |
| Digest | quotidien 08:00 | resume Telegram (bans, AIDE, lynis) |

## Enrollment CrowdSec Console

La console en ligne (gratuite) te donne :
- un dashboard web pour voir les attaques en temps reel
- les blocklists premium (plus larges que le free tier)
- alerting par email / Slack / Discord

Pour activer :

1. Cree un compte sur https://app.crowdsec.net
2. Ajoute une "Security Engine" dans la console → recupere la cle d'enrollment
3. Mets-la dans Infisical sous `/infra/vps/CROWDSEC_ENROLL_KEY`
4. Relance le bootstrap OU fais a la main : `sudo cscli console enroll <cle>`
5. Valide la machine depuis la console web

## Verifier que tout marche

```bash
# Status des services
sudo systemctl status crowdsec crowdsec-firewall-bouncer

# Decisions en cours (qui est banni, pour combien de temps)
sudo cscli decisions list

# Metriques (combien de requetes scannees, alertes levees)
sudo cscli metrics

# Collections / parsers / scenarios installes
sudo cscli hub list

# Status de l'enrollment
sudo cscli console status

# UFW
sudo ufw status verbose
```

## Je me suis banni moi-meme, help

Classique : tu as fait trop de tentatives SSH foireuses depuis ton laptop. Si tu as une session ouverte encore, ou un autre acces (KVM du provider, autre IP) :

```bash
# Liste les decisions actives
sudo cscli decisions list

# Unban par IP
sudo cscli decisions delete --ip <ton-ip>

# Ou unban par ID de decision
sudo cscli decisions delete --id <id>
```

Si tu es totalement out, passe par la console VNC/KVM de ton hebergeur.

## Ajouter / retirer une collection CrowdSec

```bash
# Voir ce qui existe
sudo cscli collections list -a

# Installer (ex: wordpress)
sudo cscli collections install crowdsecurity/wordpress

# Desinstaller
sudo cscli collections remove crowdsecurity/wordpress

# Apres n'importe quel changement
sudo systemctl reload crowdsec
```

Les collections de base (`linux`, `sshd`, `nginx`, `base-http-scenarios`, `http-cve`) sont deja installees par le bootstrap.

## Docker et UFW

Docker ecrit ses propres regles iptables pour les ports publies, **avant** celles
d'UFW : un `ports: - "8060:80"` est joignable depuis internet meme avec
`ufw default deny`. Les regles `DOCKER-USER` posees par `30_ufw_crowdsec.sh`
n'y changent rien (elles ne renvoient que vers les `ufw route`).

La protection est donc dans `/etc/docker/daemon.json` :

- `"ip": "127.0.0.1"` pour le reseau `bridge` par defaut ;
- `"default-network-opts"` -> `com.docker.network.bridge.host_binding_ipv4:
  127.0.0.1` pour les reseaux crees par compose (`"ip"` ne s'y applique
  PAS). Seuls les reseaux crees apres ce reglage en beneficient : un reseau
  plus ancien doit etre recree (`docker compose down && docker compose up -d`,
  jamais `-v`). `40_docker.sh` liste les ports Docker encore exposes.

Un port publie sans IP n'ecoute alors qu'en local (nginx fait le reverse proxy).
Pour exposer volontairement un port (ex syncthing 22000), il faut l'ecrire
explicitement : `"0.0.0.0:22000:22000"` et `"[::]:22000:22000"`.

Verifier :

```bash
ss -tlnp | grep -vE '127\.0\.0\.|\[::1\]'   # ne doit montrer que SSH, 80, 443 (+ ports voulus)
```

## Le repo est du code root

`/opt/vps-install` est execute par root (crons via `/usr/local/sbin/*` qui
pointent dans `scripts/`, `services` via sudo). Il appartient donc a `root:root`
sans ecriture pour les autres (`bootstrap.sh` et `services` le re-imposent a
chaque passage). Mise a jour :

```bash
services self-update          # = sudo git -C /opt/vps-install pull --ff-only
```

Consequence : ce qui est pousse sur `main` finit execute en root au prochain
`self-update`. Le compte GitHub est donc aussi sensible qu'un acces root.

## Risques acceptes

- **Une seule identite Infisical** pour tout le projet (le cloisonnement par
  projet est payant) : root sur un host = lecture de tous les secrets, y compris
  ceux des autres hosts.
- **Cle SSH GitHub de compte** (pas une deploy key par repo) deployee sur chaque
  host : root sur un host = ecriture sur tous les repos du compte.
- **Scripts d'install tiers** `curl | sh` (Infisical, CrowdSec) au 1er bootstrap
  uniquement, depuis les domaines officiels en HTTPS.

## Kernel hardening

Config dans `/etc/sysctl.d/99-hardening.conf`. Pour verifier qu'elle est active :

```bash
sudo sysctl net.ipv4.tcp_syncookies    # doit etre 1
sudo sysctl kernel.kptr_restrict       # doit etre 2
sudo sysctl fs.protected_symlinks      # doit etre 1
```

Pour tout voir : `sudo sysctl -a | grep -f <(cut -d= -f1 /etc/sysctl.d/99-hardening.conf | grep -v '^#' | sed 's/ //g')`.

## Pourquoi ce choix ?

- **CrowdSec** plutot que fail2ban : les blocklists sont communautaires et mises a jour en continu, pas un cron qui tire 3 fichiers une fois par jour. Detection HTTP couverte out-of-the-box (brute-force logins web, scanners, CVE connues).
- **UFW + nftables** : UFW pour la conf simple (allow SSH / 80 / 443), nftables comme moteur bas niveau (le bouncer CrowdSec s'integre dedans sans conflit).
- **Kernel sysctl** : durcissement gratuit, set-and-forget.
- **Cron `docker-prune`** : `system prune -af` (images, conteneurs, reseaux de plus de 48h) mais `volume prune -f` **sans `-a`** : seuls les volumes anonymes orphelins sont supprimes. Les volumes nommes sont gardes, car Nextcloud AIO y met sa base et `/var/www/html` et recree ses conteneurs pendant ses mises a jour.
- **Cron `apt upgrade` + reboot-if-required** : les mises a jour sont appliquees chaque nuit, et le reboot n'a lieu que si un paquet l'exige. Sans le reboot, les nouveaux noyaux restaient installes mais jamais charges.

## Lire les rapports d'audit

```bash
# Integrite des fichiers (AIDE)
sudo tail -n 100 /var/log/audit/aide.log

# Audit systeme complet (lynis)
sudo tail -n 50 /var/log/audit/lynis.log
# Score et recommandations:
sudo lynis show report /var/log/audit/lynis-report.dat
```

Les rapports sont gardes 8 semaines (logrotate weekly rotate=8).

## HSTS

Le include `/etc/nginx/include/security.conf` (present sur TOUS les vhosts) ajoute :
```
Strict-Transport-Security: max-age=63072000; includeSubDomains
```
= 2 ans de force-HTTPS apres la 1ere visite.

## Record CAA (DNS) - a faire a la main, une fois par domaine

Le record CAA dit "seul cet emetteur peut signer un cert pour ce domaine". Si un attaquant pirate ton DNS et tente d'aller chez un autre CA, le CA refuse l'emission.

A ajouter une seule fois sur chaque apex (`backlice.dev`, `alyss.cc`, ...) via l'UI Infomaniak :

1. Connexion sur https://manager.infomaniak.com
2. Domaines > [ton domaine] > Zone DNS
3. Ajouter un record :
   - **Type** : CAA
   - **Source** : `@` (apex)
   - **Flags** : `0`
   - **Tag** : `issue`
   - **Valeur** : `letsencrypt.org`
   - TTL : laisse par defaut

Optionnel : meme record avec `tag=issuewild` si tu veux explicitement autoriser les wildcards (Let's Encrypt accepte deja les wildcards via DNS-01, donc pas strictement necessaire mais propre).

Verification :
```bash
dig CAA backlice.dev +short
# Doit afficher: 0 issue "letsencrypt.org"
```

## Fast Anycast Infomaniak - GARDER DESACTIVE

L'option "Fast Anycast" sur les domaines Infomaniak **casse DNS-01** pour Let's Encrypt : les records crees via API (ce que fait `certbot-dns-infomaniak`) sont stockes en DB mais jamais publies sur les NS, donc NXDOMAIN au moment du challenge ACME.

Reference upstream : https://github.com/Infomaniak/certbot-dns-infomaniak/issues/47

**Regle** : sur CHAQUE domaine ou tu veux un cert wildcard Let's Encrypt, passe dans le panel Infomaniak > Domaine > Zone DNS > Options avancees, et **desactive Fast Anycast**. Laisse-le off en permanence (l'impact perf est minime pour un VPS perso).

Sans ca, les renouvellements cron (tous les 60j) casseront silencieusement la nuit.

## Ce qui n'est PAS fait

- Pas de WAF niveau applicatif type ModSecurity (CrowdSec + appsec couvre l'essentiel).
- Pas d'auditd.
- Pas de mise a jour automatique des images Docker (`:latest` non re-pull) : `services update <nom>`, ou le service `watchtower`.
- Pas de durcissement generalise des containers (`no-new-privileges`, `cap_drop`, `read_only`) : a ajouter service par service apres test (fait pour `pdf`).
- Pas de 2FA SSH : on assume que ta cle privee est protegee sur ton laptop. Si tu veux un cran au-dessus, ajoute `pam_google_authenticator`.
- Pas d'alerting CrowdSec temps-reel vers Telegram ou autre : a activer via `cscli notifications` si besoin (le digest quotidien ci-dessous inclut par contre le count des bans actifs).

## Alerting Telegram (digest quotidien + routage par canal)

Un bot Telegram perso envoie chaque jour a 08:00 un recap de ce que les outils d'audit ont trouve la veille. Si aucun outil n'a rien a dire, le bot ne poste rien. Le notifier est reutilisable par n'importe quel script, avec un **routage par sujet** : chaque canal Telegram recoit un type de notif separe (audit, backups, certs, etc.) plutot que tout melanger.

### Setup du bot (une fois)

1. Ouvre Telegram, cherche `@BotFather`, envoie `/newbot`. Donne-lui un nom (ex: "VPS Alyss"). Il retourne un **bot token** (`123456789:AAE...`).
2. Cree un **canal ou groupe Telegram par sujet** que tu veux avoir : `#audit-alyss`, `#backups-alyss`, `#certbot-alyss`, etc. Invite ton bot dedans (pour un canal : ajoute-le comme admin).
3. Pour chaque canal, recupere son **chat ID**. Le plus simple : envoie un message dans le canal, puis :
   ```bash
   curl -s "https://api.telegram.org/bot<TOKEN>/getUpdates" \
     | jq '.result[-5:] | .[] | .channel_post.chat | {id, title}'
   ```
   Tu y verras les derniers canaux/chats qui ont parle au bot, avec leur `id` (les ids de canaux sont negatifs, `-100xxxxxxxx`).
4. Mets dans Infisical sous `/telegram/` :
   - `TELEGRAM_BOT_TOKEN` (le meme pour tout le monde)
   - `TELEGRAM_CHAT_ID_AUDIT` (le chat id du canal audit)
   - `TELEGRAM_CHAT_ID_BACKUP`, `TELEGRAM_CHAT_ID_CERTBOT`, etc. selon les canaux que tu veux
   - `TELEGRAM_CHAT_ID` (optionnel : fallback si un script notifie sans `--target`)

### Envoi manuel pour tester

```bash
echo "Hello from $(hostname)" | sudo notify-telegram --target audit
echo "Test backup" | sudo notify-telegram --target backup
echo "Sans target" | sudo notify-telegram   # utilise le fallback TELEGRAM_CHAT_ID
```

### Utilisation par les scripts

- `audit-digest` (cron quotidien 08:00) → `--target audit`
- Tout autre script peut appeler `notify-telegram --target <nom>` :
  ```bash
  certbot-wildcard mondomaine.fr || \
    echo "Certbot a plante sur mondomaine.fr" | notify-telegram --target certbot
  ```

Si le `TELEGRAM_CHAT_ID_<TARGET>` demande n'existe pas dans Infisical, le notifier fallback sur `TELEGRAM_CHAT_ID` (le chat par defaut). Si ca aussi est absent, il skip silencieusement — rien ne casse dans le cron.
