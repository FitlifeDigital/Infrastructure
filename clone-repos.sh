#!/usr/bin/env bash
set -euo pipefail

# Kloner alle nabo-repos på develop ved siden af Infrastructure-mappen (springer eksisterende over)
PARENT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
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
  if [ -d "$repo" ]; then
    echo "✓ $repo findes allerede i $PARENT_DIR/$repo"
  else
    echo "→ Kloner $repo (develop)..."
    git clone -b develop "https://github.com/FitlifeDigital/$repo.git"
  fi
done

echo ""
echo "Alle repos er klar! Start hele stakken med:"
echo "  cd \"$PARENT_DIR/Infrastructure\" && docker compose up --build -d"
