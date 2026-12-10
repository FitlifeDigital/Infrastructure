param(
    [string]$ResourceGroup = "rg-fitlife-digital",
    [string]$Location = "norwayeast",
    [string]$VmSize = "Standard_B2s_v2"
)

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrWhiteSpace($ScriptDir)) {
    $ScriptDir = (Get-Location).Path
}

$BicepFile = Join-Path $ScriptDir "main.bicep"
if (-not (Test-Path $BicepFile)) {
    $AltBicep = Join-Path (Join-Path $ScriptDir "azure") "main.bicep"
    if (Test-Path $AltBicep) {
        $BicepFile = $AltBicep
        $ScriptDir = Split-Path -Parent $AltBicep
    } else {
        Write-Error "Kunne ikke finde main.bicep i $ScriptDir"
        exit 1
    }
}

$SshDir = Join-Path $HOME ".ssh"
$SshPrivKey = Join-Path $SshDir "id_ed25519"
$SshPubKeyFile = "$SshPrivKey.pub"

if (-not (Test-Path $SshDir)) {
    New-Item -ItemType Directory -Path $SshDir | Out-Null
}

if (-not (Test-Path $SshPubKeyFile)) {
    Write-Host "-> Genererer ny ed25519 SSH-noegle i $SshPrivKey ..." -ForegroundColor Cyan
    cmd /c "ssh-keygen -t ed25519 -f `"$SshPrivKey`" -N `"`""
}

$SshPubKey = (Get-Content -Raw $SshPubKeyFile).Trim()

# Skriv midlertidig JSON-parameterfil saa Windows az.cmd ikke splitter SSH-noeglen ved mellemrum
$ParamsFile = Join-Path $env:TEMP "fitlife-bicep-params.json"
$ParamsObj = @{
    '$schema' = "https://schema.management.azure.com/schemas/2019-04-01/deploymentParameters.json#"
    contentVersion = "1.0.0.0"
    parameters = @{
        vmSize = @{ value = $VmSize }
        sshPublicKey = @{ value = $SshPubKey }
    }
}
$JsonText = $ParamsObj | ConvertTo-Json -Depth 5
[System.IO.File]::WriteAllText($ParamsFile, $JsonText, (New-Object System.Text.UTF8Encoding($false)))

try {
    Write-Host "`n=== 1. Opretter Azure Resource Group ($ResourceGroup i $Location) ===" -ForegroundColor Green
    az group create --name $ResourceGroup --location $Location
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }

    Write-Host "`n=== 2. Validerer Bicep IaC-skabelon ===" -ForegroundColor Green
    az deployment group validate --resource-group $ResourceGroup --template-file $BicepFile --parameters "@$ParamsFile" --output none
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    Write-Host "Bicep-validering godkendt!" -ForegroundColor Green

    Write-Host "`n=== 3. Deployer Azure-infrastruktur med Bicep ===" -ForegroundColor Green
    az deployment group create --resource-group $ResourceGroup --template-file $BicepFile --parameters "@$ParamsFile" --query "properties.outputs" --output table
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
} finally {
    if (Test-Path $ParamsFile) {
        Remove-Item $ParamsFile -Force -ErrorAction SilentlyContinue
    }
}
