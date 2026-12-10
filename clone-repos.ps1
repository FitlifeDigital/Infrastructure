# Kloner alle nabo-repos på develop ved siden af Infrastructure-mappen (Windows PowerShell)
$ErrorActionPreference = "Stop"
$InfraDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$ParentDir = Split-Path -Parent $InfraDir

Push-Location $ParentDir
try {
    $Repos = @(
        "IdentityService",
        "MemberService",
        "ActivityService",
        "FollowUpService",
        "TrainingPlanService",
        "FItlifeDigital"
    )

    foreach ($Repo in $Repos) {
        if (Test-Path $Repo) {
            Write-Host "OK: $Repo findes allerede i $ParentDir\$Repo" -ForegroundColor Green
        } else {
            Write-Host "-> Kloner $Repo (develop)..." -ForegroundColor Cyan
            git clone -b develop "https://github.com/FitlifeDigital/$Repo.git"
        }
    }

    Write-Host "`nAlle repos er klar! Start hele stakken i PowerShell med:" -ForegroundColor Green
    Write-Host "  cd `"$InfraDir`"; docker compose up --build -d"
} finally {
    Pop-Location
}
