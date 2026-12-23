#!/usr/bin/env bash
# verify.sh — Contrôle post-installation : état des 12 conteneurs + santé applicative
set -u
cd "$(dirname "$0")"
fail=0
# dc() : stderr de Compose filtré (avertissements de variables non définies sans valeur informative)
dc() { docker compose "$@" 2>/dev/null; }

echo "=== Conteneurs ==="
while read -r name state; do
  [ "$state" = "running" ] || { echo "✗ $name : $state"; fail=1; continue; }
  echo "✓ $name : $state"
done < <(dc ps --format '{{.Name}} {{.State}}')

echo; echo "=== Santé applicative ==="
check() { # nom, url, codes acceptés (séparés par des espaces)
  code=$(curl -sk -o /dev/null -w '%{http_code}' -u mifos:password "$2" 2>/dev/null)
  for allowed in $3; do
    [ "$code" = "$allowed" ] && { echo "✓ $1 ($code)"; return; }
  done
  echo "✗ $1 ($code, attendu $3)"; fail=1
}
check "API Fineract /offices"      "https://127.0.0.1:8443/fineract-provider/api/v1/offices?tenantIdentifier=default" 200
check "Back-office /office/"       "https://127.0.0.1:8443/office/" 200
check "Portail client /"           "https://127.0.0.1:8443/" 200
check "Keycloak"                   "http://127.0.0.1:8082/" "200 302"   # 302 = redirect console, normal
check "Grafana"                    "http://127.0.0.1:3000/api/health" 200
check "Prometheus"                 "http://127.0.0.1:9090/-/healthy" 200

echo; echo "=== Intégration Grafana (provisioning) ==="
GPW=$(dc exec -T grafana printenv GF_SECURITY_ADMIN_PASSWORD)
for uid in prometheus loki; do
  r=$(dc exec -T grafana curl -s -u "admin:${GPW}" "http://localhost:3000/api/datasources/uid/$uid/health")
  echo "$r" | grep -q '"status":"OK"' \
    && echo "✓ datasource $uid : $r" || { echo "✗ datasource $uid : $r"; fail=1; }
done
dc exec -T grafana curl -s -u "admin:${GPW}" "http://localhost:3000/api/dashboards/uid/mifos-x-obs" | grep -q 'mifos-x-obs' \
  && echo "✓ dashboard mifos-x-obs provisionné" || { echo "✗ dashboard mifos-x-obs absent"; fail=1; }
dc exec -T prometheus wget -qO- "http://localhost:9090/api/v1/targets" | grep -qo '"health":"up"' \
  && echo "✓ cibles Prometheus (fineract/postgres/nginx) : up" || echo "⚠ vérifier les cibles Prometheus (peut nécessiter quelques minutes après Fineract)"

echo; echo "=== Versions déployées ==="
# L'image est tirée par digest : passer par le conteneur, pas par le tag :latest
IMG=$(dc ps -q mifos-app | xargs docker inspect --format '{{.Image}}' 2>/dev/null)
if [ -n "$IMG" ]; then
  docker image inspect "$IMG" --format 'Fineract (digest) {{.RepoDigests}}' | cut -c1-110
else
  echo "✗ image Fineract non trouvée"; fail=1
fi
dc exec -T mifos-app sh -c 'ls /app/libs | grep fineract-core' | sed 's/^/Fineract core: /'
dc exec -T mifos-db psql -U root -tAc 'select version()' | head -1 | sed 's/^/PostgreSQL    : /'
dc exec -T keycloak /opt/keycloak/bin/kc.sh --version | head -1 | sed 's/^/Keycloak      : /'
dc exec -T prometheus prometheus --version 2>&1 | head -1 | sed 's/^/Prometheus    : /'
dc exec -T grafana sh -c 'curl -s localhost:3000/api/health' | sed 's/^/Grafana       : /'

[ $fail -eq 0 ] && echo -e "\n✅ Stack Mifos X opérationnelle" || echo -e "\n❌ Vérifications en échec (cf. lignes ✗)"
exit $fail
