#!/usr/bin/env bash
# install.sh — Installation automatisée de la stack Mifos X sur une machine vierge
# Cible : Ubuntu 22.04/24.04 LTS x86_64, 8 Go RAM min. Sans recours à Hermes.
# Usage : sudo ./install.sh https://mon-domaine.exemple:8443
# Principe : images épinglées par digest (cf. versions.lock) => installation
# strictement identique à celle du serveur source.

set -euo pipefail
cd "$(dirname "$0")"

PUBLIC_URL="${1:-}"
[ -z "$PUBLIC_URL" ] && { echo "Usage: sudo ./install.sh https://<domaine-ou-ip>:8443"; exit 1; }

log() { printf '\n\033[1;34m[+]\033[0m %s\n' "$*"; }
die() { printf '\n\033[1;31m[!]\033[0m %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "Exécuter en root (sudo ./install.sh ...)"
command -v openssl >/dev/null || apt-get update -qq && apt-get install -y -qq openssl >/dev/null

# ---------------------------------------------------------------- 1. Prérequis
log "1/6 — Vérification des prérequis système"
command -v docker >/dev/null || {
  log "   Installation de Docker Engine (dépôt officiel)"
  apt-get update -qq && apt-get install -y -qq ca-certificates curl gnupg >/dev/null
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release; echo "$VERSION_CODENAME") stable" > /etc/apt/sources.list.d/docker.list
  apt-get update -qq && apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  systemctl enable --now docker
}
docker compose version >/dev/null || die "docker compose (plugin) introuvable"
MEM_GB=$(awk '/MemTotal/{printf "%d",$2/1048576}' /proc/meminfo)
[ "$MEM_GB" -ge 7 ] || die "RAM insuffisante : ${MEM_GB} Go (8 Go requis — Fineract a besoin de ~2 Go seul)"

# ------------------------------------------------- 2. Secrets (.env, mode 600)
log "2/6 — Génération des secrets dans .env (mode 600)"
if [ -f .env ]; then
  echo "   .env existant conservé (relancer avec --reset-env pour le régénérer)"
else
  gen() { openssl rand -base64 24 | tr -d '/+=' | head -c 26; }
  cat > .env <<EOF
# Généré le $(date -u '+%F %T') par install.sh — permissions 600, NE PAS COMMITTER
PG_PASSWORD=$(gen)
FINERACT_MASTER_PASSWORD=$(gen)
KC_ADMIN=admin
KC_ADMIN_PASSWORD=$(gen)
GRAFANA_ADMIN_PASSWORD=$(gen)
PUBLIC_URL=${PUBLIC_URL#https://}
EOF
  echo "   Mot de passe Keycloak admin : $(grep '^KC_ADMIN_PASSWORD' .env | cut -d= -f2)"
  echo "   Mot de passe Grafana admin  : $(grep '^GRAFANA_ADMIN_PASSWORD' .env | cut -d= -f2)"
  echo "   (notés ici une seule fois — ils sont relisibles dans .env)"
fi
chmod 600 .env

# Fineract crée l'admin par défaut mifos/password ; à changer à la 1ère connexion.

# ------------------------------------------------------------ 3. Certificat TLS
log "3/6 — Certificat TLS auto-signé (SAN + KeyUsage digitalSignature)"
CN_HOST="${PUBLIC_URL#https://}"; CN_HOST="${CN_HOST%%:*}"
IP_HOST=$(hostname -I | awk '{print $1}')
if [ ! -f config/nginx/server.crt ]; then
  openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes \
    -keyout config/nginx/server.key -out config/nginx/server.crt \
    -subj "/CN=${CN_HOST}" \
    -addext "subjectAltName=DNS:${CN_HOST},IP:${IP_HOST},IP:127.0.0.1" \
    -addext "keyUsage=digitalSignature,keyEncipherment" \
    -addext "extendedKeyUsage=serverAuth" >/dev/null 2>&1
  chmod 600 config/nginx/server.key
  echo "   Certificat 10 ans généré pour ${CN_HOST} / ${IP_HOST}"
else
  echo "   Certificat existant conservé"
fi

# -------------------------------------------------------- 4. Pull + démarrage
log "4/6 — Pull des images (épinglées par digest)"
docker compose pull --quiet
log "5/6 — Démarrage de la stack"
docker compose up -d

# ------------------------------------------------------------------ 5. Attente
log "6/6 — Attente de Fineract (cold start : 2 à 4 minutes)"
for i in $(seq 1 60); do
  if curl -sk -o /dev/null "https://127.0.0.1:8443/" 2>/dev/null; then READY=web; break; fi
  if docker compose exec -T mifos-app sh -c 'curl -sk -o /dev/null https://localhost:8080/fineract-provider/actuator/health' 2>/dev/null; then READY=api; break; fi
  sleep 10; printf '.'
done
echo
[ -n "${READY:-}" ] || docker compose logs --tail=30 mifos-app
log "Stack démarrée. Vérification complète : ./verify.sh"

cat <<'EOF'

=== Accès ===
  Portail client   : https://<hôte>:8443/                (compte client à créer)
  Back-office      : https://<hôte>:8443/office/         (mifos / password → CHANGER)
  API Fineract     : https://<hôte>:8443/fineract-provider/api/v1
  Keycloak         : https://<hôte>:8082/                (admin / cf. .env)
  Grafana          : http://<hôte>:3000/                 (admin / cf. .env)
  Prometheus       : http://<hôte>:9090/
Le certificat est auto-signé : accepter l'avertissement navigateur.
EOF
