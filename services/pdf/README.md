# Stirling PDF

Suite locale de manipulation PDF : merge, split, OCR, compression, conversion, signature, watermark, etc. Image officielle `frooodle/s-pdf:latest`.

Le login est **obligatoire** : le service est expose publiquement, et sans auth
n'importe qui pouvait l'utiliser (charge CPU, uploads 200 Mo, surface d'attaque
des convertisseurs).

## Install

```bash
services install pdf
```

## Secrets Infisical - `/services/pdf/`

| Cle | Exemple | Role |
|-----|---------|------|
| `ADDRESS` | `pdf.backlice.dev` | FQDN expose (server_name nginx + record DNS A) |
| `DOMAIN` | `backlice.dev` | apex pour le cert wildcard |
| `PDF_ADMIN_USER` | `admin` | compte admin cree au 1er demarrage (requis) |
| `PDF_ADMIN_PASSWORD` | (long, aleatoire) | mot de passe de ce compte (requis) |

`PDF_ADMIN_*` ne servent qu'a la creation initiale du compte (base dans
`configs/`). Les changer ensuite dans Infisical ne change pas le mot de passe :
passe par l'interface Stirling.

`service.sh` lit ces cles depuis `/etc/secrets/pdf.env` (synce par l'agent Infisical) et substitue `__ADDRESS__` / `__DOMAIN__` dans `nginx.conf` au moment du deploiement.

## Reverse proxy

- Expose : `https://<ADDRESS>`
- Cert : wildcard sur `<DOMAIN>`
- Upload max : 200 Mo

## Config de l'image (dans `docker-compose.yml`)

Ces vars sont en dur car non sensibles et pas susceptibles de changer :
- `SECURITY_ENABLELOGIN=true` / `DOCKER_ENABLE_SECURITY=true` (login requis)
- `INSTALL_BOOK_AND_ADVANCED_HTML_OPS=false` (pas besoin de Calibre)
- `LANGS=en_GB` (langue OCR)

Pour ajouter des langues OCR : edite directement `docker-compose.yml`.

## Donnees persistentes

`/var/lib/services/pdf/` (hors repo, survit aux re-installs) :
- `configs/` - config additionnelle
- `logs/` - logs conteneur
- `tessdata/` - langues OCR telechargees au fur et a mesure

## Debug

```bash
docker compose -f /opt/vps-install/services/pdf/docker-compose.yml -p pdf logs -f
cat /etc/secrets/pdf.env
```
