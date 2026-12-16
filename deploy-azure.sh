#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# FitLife Digital — Automatiseret Cloud Deployment på Azure Ubuntu 24.04 VM
# Understøtter:
#   1. Registry-baseret CD uden kildekode på serveren (Modul 8 best practice)
#   2. Automatisk fallback til build hvis GHCR-pakker endnu ikke er publiceret
#   3. Automatisk Let's Encrypt HTTPS/TLS-certifikat på Azure FQDN (--domain)
# ==============================================================================

INFRA_DIR="$(cd "$(dirname "$0")" && pwd)"
PARENT_DIR="$(cd "$INFRA_DIR/.." && pwd)"

DEPLOY_MODE="${DEPLOY_MODE:-auto}" # "registry", "build" eller "auto"
DOMAIN_NAME="${DOMAIN_NAME:-}"
LE_EMAIL="${LE_EMAIL:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --from-registry) DEPLOY_MODE="registry"; shift ;;
    --build-from-git) DEPLOY_MODE="build"; shift ;;
    --domain) DOMAIN_NAME="$2"; shift 2 ;;
    --email) LE_EMAIL="$2"; shift 2 ;;
    *) echo "Ukendt flag: $1"; exit 1 ;;
  esac
done

echo "=== 1. Tjekker Docker Engine & Docker Compose ==="
if ! command -v docker >/dev/null 2>&1; then
  echo "→ Installerer Docker Engine på Ubuntu..."
  sudo apt-get update
  sudo apt-get install -y ca-certificates curl gnupg openssl git
  sudo install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg | sudo gpg --dearmor -o /etc/apt/keyrings/docker.gpg
  sudo chmod a+r /etc/apt/keyrings/docker.gpg
  echo \
    "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu \
    $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
    sudo tee /etc/apt/sources.list.d/docker.list > /dev/null
  sudo apt-get update
  sudo apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  sudo systemctl enable --now docker
else
  echo "✓ Docker er installeret"
fi

echo ""
echo "=== 2. Tjekker produktions-.env & hemmeligheder til Vault / PostgreSQL / Grafana ==="
cd "$INFRA_DIR"
git pull --ff-only || true

if [ ! -f ".env" ]; then
  echo "→ Genererer låst .env (chmod 600) med kryptografisk stærke hemmeligheder..."
  RAND_JWT="$(openssl rand -hex 32)"
  RAND_DB="$(openssl rand -hex 16)"
  RAND_VAULT="$(openssl rand -hex 24)"
  RAND_GRAFANA="$(openssl rand -hex 12)"
  cat > .env <<EOF
HTTP_PROXY_PORT=80
HTTPS_PORT=443
FRONTEND_PORT=127.0.0.1:5100
GATEWAY_PORT=127.0.0.1:8000
TLS_DOMAIN=${DOMAIN_NAME:-fitlife-digital.cloudapp.azure.com}

REGISTRY=ghcr.io/fitlifedigital/infrastructure
IDENTITY_TAG=latest
MEMBER_TAG=latest
ACTIVITY_TAG=latest
FOLLOWUP_TAG=latest
TRAININGPLAN_TAG=latest
GATEWAY_TAG=latest
FRONTEND_TAG=latest
NGINX_TAG=latest

JWT_KEY=${RAND_JWT}
JWT_ISSUER=FitlifeIdentity
JWT_AUDIENCE=FitlifeDigital

POSTGRES_USER=postgres
POSTGRES_PASSWORD=${RAND_DB}
POSTGRES_DB=members

VAULT_TOKEN=${RAND_VAULT}
GRAFANA_USER=admin
GRAFANA_PASSWORD=${RAND_GRAFANA}
EOF
  chmod 600 .env
  echo "✓ Produktions-.env oprettet (HTTP=80 -> HTTPS=443, Gateway=8000, Vault & Grafana låst til 127.0.0.1)"
else
  echo "✓ Eksisterende .env genbruges"
fi

clone_or_update_siblings() {
  echo ""
  echo "=== Henter nyeste kode fra GitHub-organisationen FitlifeDigital ==="
  cd "$PARENT_DIR"
  REPOS=("IdentityService" "MemberService" "ActivityService" "FollowUpService" "TrainingPlanService" "FItlifeDigital")
  for repo in "${REPOS[@]}"; do
    if [ -d "$repo/.git" ]; then
      git -C "$repo" fetch origin
      git -C "$repo" checkout main 2>/dev/null || git -C "$repo" checkout develop
      git -C "$repo" pull --ff-only || true
    else
      git clone -b main "https://github.com/FitlifeDigital/$repo.git" 2>/dev/null \
        || git clone -b develop "https://github.com/FitlifeDigital/$repo.git"
    fi
  done
  cd "$INFRA_DIR"
}

echo ""
echo "=== 3. Starter hele FitLife Digital Cloud-stakken (inkl. 2x MemberService, Nginx TLS, Vault, Loki & Grafana) ==="
if [ "$DEPLOY_MODE" = "registry" ]; then
  echo "→ Trækker versionerede container-images fra Container Registry (ingen kildekode på serveren)..."
  sudo docker compose -f docker-compose.yml -f docker-compose.prod.yml pull
  sudo docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d --remove-orphans
elif [ "$DEPLOY_MODE" = "auto" ]; then
  if sudo docker compose -f docker-compose.yml -f docker-compose.prod.yml pull 2>/dev/null; then
    echo "✓ Versionerede images fundet i Container Registry — deployer uden kildekode på serveren!"
    sudo docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d --remove-orphans
  else
    echo "ℹ Registry-images er private eller ikke pushet endnu — falder sikkert tilbage til git-build..."
    clone_or_update_siblings
    sudo docker compose up --build -d --remove-orphans
  fi
else
  clone_or_update_siblings
  sudo docker compose up --build -d --remove-orphans
fi

# Valgfrit: Udsted ægte Let's Encrypt TLS-certifikat til Azure FQDN
if [ -n "$DOMAIN_NAME" ] && [ -n "$LE_EMAIL" ]; then
  echo ""
  echo "=== 4. Udsteder betroet Let's Encrypt HTTPS-certifikat for ${DOMAIN_NAME} ==="
  mkdir -p "$INFRA_DIR/certs" "$INFRA_DIR/letsencrypt"
  WEBROOT_VOL="$(sudo docker volume ls --format '{{.Name}}' | grep 'certbot-webroot' | head -n 1)"
  if [ -n "$WEBROOT_VOL" ]; then
    sudo docker run --rm \
      -v "${INFRA_DIR}/letsencrypt:/etc/letsencrypt" \
      -v "${WEBROOT_VOL}:/var/www/certbot" \
      certbot/certbot certonly --webroot -w /var/www/certbot \
      -d "$DOMAIN_NAME" --email "$LE_EMAIL" --agree-tos --non-interactive || true

    if sudo test -f "${INFRA_DIR}/letsencrypt/live/${DOMAIN_NAME}/fullchain.pem"; then
      sudo cp -L "${INFRA_DIR}/letsencrypt/live/${DOMAIN_NAME}/fullchain.pem" "$INFRA_DIR/certs/fullchain.pem"
      sudo cp -L "${INFRA_DIR}/letsencrypt/live/${DOMAIN_NAME}/privkey.pem" "$INFRA_DIR/certs/privkey.pem"
      sudo docker compose exec -T nginx nginx -s reload
      echo "✓ Let's Encrypt TLS-certifikat aktiveret på https://${DOMAIN_NAME}"
    fi
  fi
fi

echo ""
echo "=== Venter på container healthchecks... ==="
sleep 8
sudo docker compose ps

PUBLIC_IP="$(curl -fsS --max-time 3 https://ifconfig.me || echo '<DIN-AZURE-IP>')"
HOST_DISPLAY="${DOMAIN_NAME:-$PUBLIC_IP}"

echo ""
echo "============================================================================"
echo " FitLife Digital Cloud Platform er LIVE!"
echo " • HTTPS Frontend & Gateway (Nginx TLS): https://${HOST_DISPLAY}"
echo " • Platform Status (10 komponenter):     https://${HOST_DISPLAY}/status"
echo " • Direkte API-Gateway (Postman):        http://${HOST_DISPLAY}:8000/status"
echo " • Grafana & Vault via sikker SSH-tunnel fra din Mac:"
echo "   ssh -L 3000:127.0.0.1:3000 -L 8200:127.0.0.1:8200 azureuser@${HOST_DISPLAY}"
echo "============================================================================"
