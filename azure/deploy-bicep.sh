#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# FitLife Digital — Provisionering af Azure-infrastruktur med Bicep (Modul 15)
# Følger processen: az group create -> az deployment group validate -> create
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RG_NAME="${RG_NAME:-rg-fitlife-digital}"
LOCATION="${LOCATION:-swedencentral}"
SSH_KEY_FILE="${SSH_KEY_FILE:-$HOME/.ssh/id_ed25519.pub}"

if [ ! -f "$SSH_KEY_FILE" ]; then
  echo "→ Ingen SSH-nøgle fundet på $SSH_KEY_FILE — genererer ny ed25519 SSH-nøgle..."
  ssh-keygen -t ed25519 -f "${SSH_KEY_FILE%.pub}" -N ""
fi

SSH_PUB_KEY="$(cat "$SSH_KEY_FILE")"

echo "=== 1. Opretter Azure Resource Group ($RG_NAME i $LOCATION) ==="
az group create --name "$RG_NAME" --location "$LOCATION"

echo ""
echo "=== 2. Validerer Bicep IaC-skabelon (az deployment group validate) ==="
az deployment group validate \
  --resource-group "$RG_NAME" \
  --template-file "$SCRIPT_DIR/main.bicep" \
  --parameters sshPublicKey="$SSH_PUB_KEY"

echo ""
echo "=== 3. Deployer Azure-infrastruktur med Bicep (az deployment group create) ==="
az deployment group create \
  --resource-group "$RG_NAME" \
  --template-file "$SCRIPT_DIR/main.bicep" \
  --parameters sshPublicKey="$SSH_PUB_KEY" \
  --query "properties.outputs" \
  --output table
