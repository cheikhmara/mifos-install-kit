#!/usr/bin/env bash
# update.sh — Mise à jour complète et sécurisée de la stack Mifos X
#
# Usage : sudo ./update.sh
#
# Séquence automatisée :
#   1. Contrôles préalables (root, docker, exécutable depuis le dépôt cloné)
#   2. Sauvegarde AVANT mise à jour : pg_dump chiffré des bases + configs + .env
#   3. git pull (récupération des correctifs depuis GitHub)
#   4. Détection des fichiers modifiés → actions ciblées :
#        - docker-compose.yml      -> pull images + up -d
#        - config/nginx            -> restart proxy
#        - config/prometheus       -> restart prometheus
#        - config/loki|promtail    -> restart loki promtail
#        - config/grafana          -> restart grafana (provisioning)
#        - init.sh / scripts .sh   -> rien à redémarrer
#   5. Vérification post-mise à jour (verify.sh) — doit finir en exit 0
#   6. Purge des sauvegardes > 30 jours
#
# En cas d'échec de la vérification finale, propose la restauration
# depuis la sauvegarde créée en étape 2 (restore.sh).

set -uo pipefail
cd "$(dirname "$0")"

STAMP=$(date +%Y%m%d_%H%M%S)
BACKUP_DIR="${BACKUP_DIR:-/opt/mifos-backups}"   # surcharge possible : BACKUP_DIR=/media/sauvegardes sudo ./update.sh
LOG="$BACKUP_DIR/update_$STAMP.log"
KEEP_DAYS="${KEEP_DAYS:-30}"

log()  { printf '[%s] %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"; }
fail() { log "ERREUR: $*"; echo -e "\n❌ Échec — voir $LOG"; exit 1; }
run()  { log ">> $*"; "$@" >>"$LOG" 2>&1; }

if [ "$(id -u)" -ne 0 ] && [ -z "${UPDATE_ALLOW_NONROOT:-}" ]; then echo "Usage: sudo ./update.sh"; exit 1; fi
command -v docker >/dev/null || fail "docker introuvable"
[ -f docker-compose.yml ] || fail "exécuter depuis le répertoire du dépôt (docker-compose.yml absent)"
mkdir -p "$BACKUP_DIR"; : > "$LOG"

# ══════════════════════════════════ 1. SAUVEGARDE AVANT MISE À JOUR ══════
log "── 1/5 Sauvegarde préalable (pg_dump chiffré + configs + .env)"

# PG_PASSWORD (convention kit) ou POSTGRES_PASSWORD (env legacy)
PG_PASSWORD=$(grep -m1 -E '^(PG_PASSWORD|POSTGRES_PASSWORD)=' .env 2>/dev/null | cut -d= -f2)
[ -n "$PG_PASSWORD" ] || fail ".env introuvable ou PG_PASSWORD/POSTGRES_PASSWORD absent — stack installée avec install.sh ?"

BACKUP="$BACKUP_DIR/backup_$STAMP"
mkdir -p "$BACKUP"

dump_db() { # dump_db <base> : pg_dump compressé (stderr -> journal)
  log "  >> pg_dump $1"
  docker compose exec -T mifos-db pg_dump -U root -d "$1" 2>>"$LOG" | gzip > "$BACKUP/$1.sql.gz" \
    || { echo "  (base $1 : dump en échec — cf. journal)"; return 1; }
}
dump_db fineract_tenants || fail "pg_dump fineract_tenants"
dump_db fineract_default || fail "pg_dump fineract_default"
dump_db keycloak_db || log "  (keycloak_db ignorée — Keycloak non branché)"

# Volumes de données bruts (certificats Grafana/Prometheus, identifiants Keycloak)
for v in pg_data keycloak_data grafana_data loki_data; do
  run docker run --rm -v "mifos_$v":/src:ro -v "$BACKUP":/dst alpine \
      tar czf "/dst/vol_$v.tgz" -C /src . || log "  (volume $v non sauvegardé)"
done

# Configuration + .env (permissions préservées)
cp -a config "$BACKUP/config"
cp -a .env docker-compose.yml versions.lock "$BACKUP/" 2>/dev/null || true

# Chiffrement AES-256 du dossier complet (clé : .backup_key, générée une fois)
KEYFILE="$BACKUP_DIR/.backup_key"
[ -f "$KEYFILE" ] || { openssl rand -base64 48 > "$KEYFILE"; chmod 600 "$KEYFILE"; }
log "  >> chiffrement AES-256 de l'archive"
tar czf - -C "$BACKUP_DIR" "backup_$STAMP" 2>>"$LOG" \
  | openssl enc -aes-256-cbc -pbkdf2 -salt \
      -out "$BACKUP_DIR/backup_$STAMP.tgz.enc" -pass file:"$KEYFILE" 2>>"$LOG" \
  || fail "chiffrement de la sauvegarde"
rm -rf "$BACKUP"
chmod 600 "$BACKUP_DIR/backup_$STAMP.tgz.enc"
log "  Sauvegarde chiffrée : $BACKUP_DIR/backup_$STAMP.tgz.enc"
log "  (clé de déchiffrement : $KEYFILE — à conserver hors serveur, sinon sauvegarde inutilisable)"

# ══════════════════════════════════ 2. RÉCUPÉRATION DES CORRECTIFS ══════
log "── 2/5 git pull"
CHANGED=$(git pull --ff-only origin main 2>&1 | tee -a "$LOG" | grep -E '^\s+(config|docker|install|verify|versions|README|\.gitignore)' | awk '{print $NF}' || true)
[ -n "$CHANGED" ] && log "  Fichiers mis à jour : $(echo $CHANGED | tr '\n' ' ')" || log "  Déjà à jour"

# ══════════════════════════════════ 3. ACTIONS CIBLÉES ══════════════════
log "── 3/5 Application des changements"
case "$CHANGED" in
  *docker-compose.yml*)
    log "  compose modifié -> pull + up -d (recréation ciblée des services)"
    run docker compose pull
    run docker compose up -d
    log "  Cold start Fineract : 2-4 minutes"
    ;;
esac
echo "$CHANGED" | grep -q 'config/nginx'      && { log "  nginx modifié      -> restart proxy (montage par inode)"; run docker compose restart proxy; }
echo "$CHANGED" | grep -q 'config/prometheus' && { log "  prometheus modifié -> restart prometheus"; run docker compose restart prometheus; }
echo "$CHANGED" | grep -qE 'config/(loki|promtail)' && { log "  loki/promtail modifiés -> restart"; run docker compose restart loki promtail; }
echo "$CHANGED" | grep -q 'config/grafana'    && { log "  grafana modifié    -> restart grafana"; run docker compose restart grafana; }
echo "$CHANGED" | grep -qE '(install|verify|update)\.sh' && { log "  scripts mis à jour -> chmod +x"; chmod +x install.sh verify.sh update.sh; }
[ -z "$CHANGED" ] && log "  Aucun changement applicatif"

# ══════════════════════════════════ 4. VÉRIFICATION FINALE ══════════════
log "── 4/5 Vérification (verify.sh)"
if bash verify.sh >>"$LOG" 2>&1; then
  log "  ✅ verify.sh : exit 0"
else
  log "  ❌ verify.sh en échec"
  log "  Restauration possible : sudo ./restore.sh $BACKUP_DIR/backup_$STAMP.tgz.enc"
  tail -20 "$LOG"
  echo -e "\n❌ Vérification en échec — sauvegarde conservée : $BACKUP_DIR/backup_$STAMP.tgz.enc"
  exit 1
fi

# ══════════════════════════════════ 5. PURGE DES VIEILLES SAUVEGARDES ════
log "── 5/5 Purge des sauvegardes > $KEEP_DAYS jours"
find "$BACKUP_DIR" -name 'backup_*.tgz.enc' -mtime +$KEEP_DAYS -delete
COUNT=$(ls -1 "$BACKUP_DIR"/backup_*.tgz.enc 2>/dev/null | wc -l)
log "  Sauvegardes conservées : $COUNT"
log "✅ Mise à jour terminée avec succès"
echo -e "\n✅ Mise à jour terminée — journal complet : $LOG"
