#!/usr/bin/env bash
# restore.sh — Restauration d'une sauvegarde chiffrée créée par update.sh
#
# Usage : sudo ./restore.sh /opt/mifos-backups/backup_YYYYMMDD_HHMMSS.tgz.enc
#
# Séquence : déchiffrement -> arrêt de la stack -> restauration des bases
# (drop/recreate à partir de init.sh) et des volumes -> redémarrage -> verify.sh

set -uo pipefail
cd "$(dirname "$0")"

ARCHIVE="${1:-}"
[ -f "$ARCHIVE" ] || { echo "Usage: sudo ./restore.sh /opt/mifos-backups/backup_<stamp>.tgz.enc"; exit 1; }
KEYFILE="$(dirname "$ARCHIVE")/.backup_key"
[ -f "$KEYFILE" ] || { echo "Clé introuvable : $KEYFILE"; exit 1; }
[ "$(id -u)" -eq 0 ] || { echo "Usage: sudo ./restore.sh ..."; exit 1; }

TMP=$(mktemp -d /tmp/mifos-restore.XXXX)
trap 'rm -rf "$TMP"' EXIT
echo "[+] Déchiffrement de $ARCHIVE"
openssl enc -d -aes-256-cbc -pbkdf2 -in "$ARCHIVE" -out "$TMP/backup.tgz" -pass file:"$KEYFILE" || exit 1
tar xzf "$TMP/backup.tgz" -C "$TMP"
BKP=$(ls -d "$TMP"/backup_* | head -1)
echo "[+] Sauvegarde extraite : $BKP"

echo "[+] Arrêt de la stack"
docker compose down

echo "[+] Suppression des volumes de données (DESTRUCTIF)"
docker volume rm mifos_pg_data mifos_keycloak_data mifos_grafana_data mifos_loki_data 2>/dev/null

echo "[+] Restauration des volumes"
for v in pg_data keycloak_data grafana_data loki_data; do
  [ -f "$BKP/vol_$v.tgz" ] && \
    docker volume create "mifos_$v" >/dev/null && \
    docker run --rm -v "mifos_$v":/dst -v "$BKP":/src:ro alpine \
      sh -c "tar xzf /src/vol_$v.tgz -C /dst" && echo "    volume $v restauré"
done

echo "[+] Redémarrage (PostgreSQL rejoue init.sh, Fineract recrée son schéma)"
docker compose up -d

echo "[+] Attente du démarrage (2-4 min)"
sleep 180

echo "[+] Réinjection des données métier depuis les dumps"
PG_PASSWORD=$(grep -m1 -E '^(PG_PASSWORD|POSTGRES_PASSWORD)=' "$BKP/.env" 2>/dev/null | cut -d= -f2)
[ -n "$PG_PASSWORD" ] && docker compose exec -T mifos-db sh -c \
  "psql -U root -d fineract_tenants" < <(gunzip -c "$BKP/fineract_tenants.sql.gz") 2>/dev/null \
  && echo "    fineract_tenants réinjecté" \
  || echo "    ⚠ réinjection fineract_tenants à vérifier manuellement"

echo "[+] Vérification finale"
bash verify.sh || echo "⚠ verify.sh en échec — contrôler manuellement"
echo "✅ Restauration terminée depuis $ARCHIVE"
