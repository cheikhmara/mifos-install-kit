# Kit d'installation automatisée — Stack Mifos X

Réplication à l'identique de la stack Mifos X / Apache Fineract du serveur source
(`hermes-contaba.atlantic-tec.net`) vers toute machine Ubuntu 22.04/24.04 x86_64,
**sans recours à Hermes** : un seul script `install.sh`, `docker` et `openssl` suffisent.

## Reproductibilité exacte

Toutes les images sont **épinglées par digest SHA256** (extraites du serveur source le
21/12/2026 — voir `versions.lock`) : `docker compose pull` ramène exactement les mêmes
bits, y compris pour les tags `:latest`.

## Installation (machine cible)

```bash
tar xzf mifos-install-kit.tar.gz && cd mifos-install-kit
sudo ./install.sh https://<domaine-ou-ip>:8443   # génère secrets + certificat TLS
sudo ./verify.sh                                 # contrôle des 12 conteneurs + santé
```

Le script :
1. installe Docker Engine + Compose si absents (dépôt officiel) ;
2. génère `.env` (mode 600) avec des mots de passe aléatoires (PostgreSQL, Keycloak, Grafana) ;
3. génère un certificat TLS auto-signé 10 ans avec SAN (domaine + IP) et
   `keyUsage=digitalSignature` (sinon Chrome : `ERR_SSL_KEY_USAGE_INCOMPATIBLE`) ;
4. pull + up de la stack ; Fineract démarre en 2–4 min (`JAVA_OPTS -Xmx1536m` + `mem_limit 2g`
   sont obligatoires, sinon crash-loop OOM).

## Versions exactes installées (source)

| Composant | Image | Version |
|---|---|---|
| Backend Fineract | apache/fineract:latest @ d5c512cfc6fe… | **1.16.0-SNAPSHOT** (Spring Boot 4.1.0, Java 25.0.4.1) |
| Base de données | postgres:16-alpine @ 721873c34ceb… | **PostgreSQL 16.15** |
| Portail client | openmf/web-app:master @ a4e8c9c739e2… | branche master (openMF/online-banking, rev 2a361e8a) |
| Back-office | openmf/web-app:1.14 @ 948255251a83… | **Mifos X Web App 1.14** |
| SSO/OIDC | quay.io/keycloak/keycloak @ b0f60d489d51… | **Keycloak 26.8.0** (start-dev) |
| Reverse proxy | nginx:alpine @ df221db836e1… | **nginx 1.31.6** |
| Métriques | prom/prometheus @ efd719c99d83… | **Prometheus 3.15.0** |
| Dashboards | grafana/grafana @ b28bae15e219… | **Grafana 13.2.3** |
| Exporter PG | prometheuscommunity/postgres-exporter @ 3b8e05a8… | **0.21.1** |
| Exporter nginx | nginx/nginx-prometheus-exporter @ a29a3292… | **1.5.4** |
| Logs | grafana/loki @ 4c86f2ad5003… | **Loki 3.7.11** |
| Agent logs | grafana/promtail @ 6cfa64ec432b… | **Promtail 3.6.8** |
| Moteur hôte | — | Docker Engine 29.8.2 / Compose v5.6.0 / Ubuntu 24.04 |

Digests complets dans `versions.lock`.

## Contenu

- `install.sh` — installation automatisée (prérequis → secrets → TLS → up)
- `verify.sh` — vérification post-install (conteneurs, santé API/portails, versions)
- `docker-compose.yml` — stack épinglée par digest, secrets externalisés dans `.env`
- `versions.lock` — liste image@digest + version logicielle de chaque composant
- `config/` — configs copiées du serveur source : nginx (reverse proxy HTTPS, routes
  `/office/` + correctif CSS du portail), PostgreSQL (`init.sh`), Prometheus, Loki,
  Promtail, Grafana (provisioning + dashboard `mifos-x-obs`)

## Après installation (sécurité)

- Changer `mifos/password` (admin Fineract) et les mots de passe du `.env` restent à protéger : `chmod 600 .env`.
- `docker compose down` / `up -d` pour arrêt/relance ; toute modification d'un fichier
  monté seul (ex. `config/nginx/default.conf`) exige un **restart du conteneur** (montage par inode).
- cAdvisor est volontairement absent (incompatible Docker 29/overlayfs).
- Le pare-feu de l'hébergeur doit autoriser 8443 (et 3000/8082/9090 si publics).
- Keycloak tourne en `start-dev` et n'est pas encore branché à Fineract (Basic auth active).
