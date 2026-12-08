#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# FitLife Digital — Automatisk opsætning & opdatering på Azure Ubuntu 24.04 VM
# Kan køres både ved første opstart og hver gang der skal deployes nye ændringer
# ==============================================================================

INFRA_DIR="$(cd "$(dirname "$0")" && pwd)"
PARENT_DIR="$(cd "$INFRA_DIR/.." && pwd)"

echo "=== 1. Tjekker Docker & Docker Compose ==="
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
  echo "✓ Docker er allerede installeret"
fi

echo ""
echo "=== 2. Kloner / opdaterer alle FitLife Digital repositories (develop) ==="
cd "$PARENT_DIR"

REPOS=(
  "IdentityService"
  "MemberService"
  "ActivityService"
  "FollowUpService"
  "TrainingPlanService"
  "FItlifeDigital"
)

for repo in "${REPOS[@]}"; do
  if [ -d "$repo/.git" ]; then
    echo "→ Opdaterer $repo (develop)..."
    git -C "$repo" fetch origin
    git -C "$repo" checkout develop
    git -C "$repo" pull --ff-only origin develop
  else
    echo "→ Kloner $repo (develop)..."
    git clone -b develop "https://github.com/FitlifeDigital/$repo.git"
  fi
done

echo "→ Opdaterer Infrastructure..."
git -C "$INFRA_DIR" pull --ff-only || true

echo ""
echo "=== 3. Tjekker produktions-.env med stærke secrets ==="
cd "$INFRA_DIR"
if [ ! -f ".env" ]; then
  echo "→ Genererer ny .env med kryptografisk stærke hemmeligheder og FRONTEND_PORT=80..."
  RAND_JWT="$(openssl rand -hex 32)"
  RAND_DB="$(openssl rand -hex 16)"
  cat > .env <<EOF
FRONTEND_PORT=80
GATEWAY_PORT=8000

JWT_KEY=${RAND_JWT}
JWT_ISSUER=FitlifeIdentity
JWT_AUDIENCE=FitlifeDigital

POSTGRES_USER=postgres
POSTGRES_PASSWORD=${RAND_DB}
POSTGRES_DB=members
EOF
  chmod 600 .env
  echo "✓ .env oprettet (FRONTEND_PORT=80, GATEWAY_PORT=8000)"
else
  echo "✓ Eksisterende .env beholdes"
fi

echo ""
echo "=== 4. Bygger og starter alle 10 containere ==="
sudo docker compose up --build -d --remove-orphans

echo ""
echo "=== 5. Venter på at services er klar... ==="
sleep 8
sudo docker compose ps

PUBLIC_IP="$(curl -fsS --max-time 3 https://ifconfig.me || echo '<DIN-AZURE-IP>')"
echo ""
echo "=================================================================="
echo " FitLife Digital er nu live!"
echo " • Frontend (Medlemsapp & Trænerportal): http://${PUBLIC_IP}"
echo " • API-Gateway & Platform-status:        http://${PUBLIC_IP}:8000/status"
echo "=================================================================="
