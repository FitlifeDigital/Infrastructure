#!/usr/bin/env bash
set -euo pipefail

# ==============================================================================
# FitLife Digital — Provisionering af Azure-infrastruktur med Bicep (Modul 15)
# Følger processen: az group create -> az deployment group validate -> create
# ==============================================================================

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
RG_NAME="${RG_NAME:-rg-fitlife-digital}"
LOCATION="${LOCATION:-norwayeast}"
VM_SIZE="${VM_SIZE:-Standard_B2s_v2}"
SSH_KEY_FILE="${SSH_KEY_FILE:-$HOME/.ssh/id_ed25519.pub}"

if [ ! -f "$SSH_KEY_FILE" ]; then
  echo "→ Ingen SSH-nøgle fundet på $SSH_KEY_FILE — genererer ny ed25519 SSH-nøgle..."
  ssh-keygen -t ed25519 -f "${SSH_KEY_FILE%.pub}" -N ""
fi

SSH_PUB_KEY="$(cat "$SSH_KEY_FILE")"

EXISTING_LOC="$(az group show --name "$RG_NAME" --query location -o tsv 2>/dev/null || true)"
if [ -n "$EXISTING_LOC" ] && [ "$EXISTING_LOC" != "$LOCATION" ]; then
  RES_COUNT="$(az resource list --resource-group "$RG_NAME" --query "length(@)" -o tsv 2>/dev/null || echo 1)"
  if [ "$RES_COUNT" = "0" ]; then
    echo "→ Sletter tom Resource Group '$RG_NAME' i '$EXISTING_LOC' så den kan oprettes i tilladt region '$LOCATION'..."
    az group delete --name "$RG_NAME" --yes
  fi
fi

echo "=== 1. Opretter Azure Resource Group ($RG_NAME i $LOCATION) ==="
az group create --name "$RG_NAME" --location "$LOCATION"

echo ""
echo "=== 2. Validerer Bicep IaC-skabelon (az deployment group validate) ==="
az deployment group validate \
  --resource-group "$RG_NAME" \
  --template-file "$SCRIPT_DIR/main.bicep" \
  --parameters location="$LOCATION" vmSize="$VM_SIZE" sshPublicKey="$SSH_PUB_KEY" >/dev/null
echo "✓ Bicep-validering godkendt!"

echo ""
echo "=== 3. Deployer Azure-infrastruktur med Bicep (az deployment group create) ==="
az deployment group create \
  --resource-group "$RG_NAME" \
  --template-file "$SCRIPT_DIR/main.bicep" \
  --parameters location="$LOCATION" vmSize="$VM_SIZE" sshPublicKey="$SSH_PUB_KEY" \
  --query "properties.outputs" \
  --output table
