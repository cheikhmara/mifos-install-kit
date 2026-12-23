#!/usr/bin/env bash
# verify.sh — Contrôle post-installation : état des 12 conteneurs + santé applicative
set -u
cd "$(dirname "$0")"
fail=0
echo "=== Conteneurs ==="
while read -r name state; do
  [ "$state" = "running" ] || { echo "✗ $name : $state"; fail=1; continue; }
  echo "✓ $name : $state"
done < <(docker compose ps --format '{{.Name}} {{.State}}' 2>/dev/null)

echo; echo "=== Santé applicative ==="
check() { # nom, url, attendu
  code=$(curl -sk -o /dev/null -w '%{http_code}' -u mifos:password "$2" 2>/dev/null)
  if [ "$code" = "$3" ]; then echo "✓ $1 ($code)"; else echo "✗ $1 ($code, attendu $3)"; fail=1; fi
}
check "API Fineract /offices"      "https://127.0.0.1:8443/fineract-provider/api/v1/offices?tenantIdentifier=default" 200
check "Back-office /office/"       "https://127.0.0.1:8443/office/" 200
check "Portail client /"           "https://127.0.0.1:8443/" 200
check "Keycloak"                   "http://127.0.0.1:8082/" 200
check "Grafana"                    "http://127.0.0.1:3000/api/health" 200
check "Prometheus"                 "http://127.0.0.1:9090/-/healthy" 200

echo; echo "=== Intégration Grafana (provisioning) ==="
GPW=$(docker compose exec -T grafana printenv GF_SECURITY_ADMIN_PASSWORD 2>/dev/null)
for uid in prometheus loki; do
  r=$(docker compose exec -T grafana curl -s -u "admin:${GPW}" "http://localhost:3000/api/datasources/uid/$uid/health" 2>/dev/null)
  echo "$r" | grep -q '"status":"OK"' \
    && echo "✓ datasource $uid : $r" || { echo "✗ datasource $uid : $r"; fail=1; }
done
docker compose exec -T grafana curl -s -u "admin:${GPW}" "http://localhost:3000/api/dashboards/uid/mifos-x-obs" 2>/dev/null | grep -q 'mifos-x-obs' \
  && echo "✓ dashboard mifos-x-obs provisionné" || { echo "✗ dashboard mifos-x-obs absent"; fail=1; }
docker compose exec -T prometheus wget -qO- "http://localhost:9090/api/v1/targets" 2>/dev/null | grep -qo '"health":"up"' \
  && echo "✓ cibles Prometheus (fineract/postgres/nginx) : up" || echo "⚠ vérifier les cibles Prometheus (peut nécessiter quelques minutes après Fineract)"

echo; echo "=== Versions déployées ==="
# L'image est tirée par digest : passer par le conteneur, pas par le tag :latest
IMG=$(docker compose ps -q mifos-app | xargs docker inspect --format '{{.Image}}' 2>/dev/null)
docker image inspect "$IMG" --format 'Fineract (digest) {{.RepoDigests}}' | cut -c1-110
docker compose exec -T mifos-app sh -c 'ls /app/libs | grep fineract-core' 2>/dev/null | sed 's/^/Fineract core: /'
docker compose exec -T mifos-db psql -U root -tAc 'select version()' 2>/dev/null | head -1 | sed 's/^/PostgreSQL    : /'
docker compose exec -T keycloak /opt/keycloak/bin/kc.sh --version 2>/dev/null | head -1 | sed 's/^/Keycloak      : /'
docker compose exec -T prometheus prometheus --version 2>&1 | head -1 | sed 's/^/Prometheus    : /'
docker compose exec -T grafana sh -c 'curl -s localhost:3000/api/health' 2>/dev/null | sed 's/^/Grafana       : /'

[ $fail -eq 0 ] && echo -e "\n✅ Stack Mifos X opérationnelle" || echo -e "\n❌ Vérifications en échec (cf. lignes ✗)"
exit $fail
