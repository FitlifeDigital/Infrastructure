# ==============================================================================
# FitLife Digital — Provisionering af Azure-infrastruktur med Bicep (PowerShell)
# Til Windows 10/11 (PowerShell / Windows Terminal)
# Følger processen: az group create -> az deployment group validate -> create
# ==============================================================================

param(
    [string]$ResourceGroup = "rg-fitlife-digital",
    [string]$Location = "swedencentral",
    [string]$VmSize = "Standard_B2ms"
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$SshDir = Join-Path $HOME ".ssh"
$SshPrivKey = Join-Path $SshDir "id_ed25519"
$SshPubKeyFile = "$SshPrivKey.pub"

if (-not (Test-Path $SshDir)) {
    New-Item -ItemType Directory -Path $SshDir | Out-Null
}

if (-not (Test-Path $SshPubKeyFile)) {
    Write-Host "-> Ingen SSH-noegle fundet paa $SshPubKeyFile - genererer ny ed25519 SSH-noegle..." -ForegroundColor Cyan
    cmd /c "ssh-keygen -t ed25519 -f `"$SshPrivKey`" -N `"`""
}

$SshPubKey = (Get-Content -Raw $SshPubKeyFile).Trim()
$BicepFile = Join-Path $ScriptDir "main.bicep"

Write-Host "`n=== 1. Opretter Azure Resource Group ($ResourceGroup i $Location) ===" -ForegroundColor Green
az group create --name $ResourceGroup --location $Location

Write-Host "`n=== 2. Validerer Bicep IaC-skabelon (az deployment group validate) ===" -ForegroundColor Green
az deployment group validate `
    --resource-group $ResourceGroup `
    --template-file $BicepFile `
    --parameters vmSize=$VmSize sshPublicKey="$SshPubKey" | Out-Null
Write-Host "Bicep-validering godkendt!" -ForegroundColor Green

Write-Host "`n=== 3. Deployer Azure-infrastruktur med Bicep (az deployment group create) ===" -ForegroundColor Green
az deployment group create `
    --resource-group $ResourceGroup `
    --template-file $BicepFile `
    --parameters vmSize=$VmSize sshPublicKey="$SshPubKey" `
    --query "properties.outputs" `
    --output table
