# Démarrage de RelicBox. Compatible avec Windows PowerShell 5.1, présent sur tout Windows.
# Installe ce qui manque avec winget, après accord, puis ouvre l'interface dans PowerShell 7.
param([switch]$Check)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Windows.Forms
$root = Split-Path (Split-Path $PSScriptRoot)
$local = [Environment]::GetFolderPath('LocalApplicationData')

function Update-Path {
    $env:Path = @($env:Path, [Environment]::GetEnvironmentVariable('Path', 'Machine'), [Environment]::GetEnvironmentVariable('Path', 'User'),
        "$local\Microsoft\WindowsApps", "$local\Microsoft\WinGet\Links", "$root\bin") -join ';'
}
function Find-Shell {
    $candidates = @(
        "$local\Microsoft\WindowsApps\pwsh.exe"
        "$env:ProgramFiles\PowerShell\7\pwsh.exe"
        @(Get-Command pwsh -All -CommandType Application -ErrorAction SilentlyContinue | ForEach-Object Source)
    ) | Where-Object { $_ } | Select-Object -Unique
    foreach ($path in $candidates) {
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
        try {
            $version = & $path -NoProfile -Command '$PSVersionTable.PSVersion.ToString()' 2>$null
            if ($LASTEXITCODE -eq 0 -and $version -match '^(\d+\.\d+)' -and [version]$Matches[1] -ge [version]'7.5') { return $path }
        }
        catch { continue }
    }
}
function Test-Tool([string]$Name) {
    if (Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue) { return $true }
    [bool](Get-ChildItem "$local\Microsoft\WinGet\Packages\*\$Name*.exe", "$local\Microsoft\WinGet\Packages\*\*\$Name*.exe" -ErrorAction SilentlyContinue)
}
function Get-Missing {
    if (-not (Find-Shell)) { [pscustomobject]@{ Name = 'PowerShell 7'; Id = 'Microsoft.PowerShell' } }
    if (-not (Test-Tool 'age-keygen')) { [pscustomobject]@{ Name = 'age (chiffrement)'; Id = 'FiloSottile.age' } }
    if (-not (Test-Tool 'restic')) { [pscustomobject]@{ Name = 'restic (sauvegarde)'; Id = 'restic.restic' } }
}

try {
    Update-Path
    $missing = @(Get-Missing)
    if ($Check) { "Manquants : $($missing.Count) $($missing.Name -join ', ') ; PowerShell : $(Find-Shell)"; return }
    if ($missing) {
        $text = "RelicBox a besoin de ces outils :`n`n- $($missing.Name -join "`n- ")`n`nLes installer maintenant avec winget ?"
        if ([Windows.Forms.MessageBox]::Show($text, 'RelicBox', 'YesNo', 'Question') -ne 'Yes') { return }
        if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
            # Sur un compte neuf, winget est présent mais pas encore activé.
            Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe
            Update-Path
        }
        $exitCodes = @{}
        foreach ($tool in $missing) {
            Write-Host "Installation : $($tool.Name)"
            winget install --id $tool.Id --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
            $exitCodes[$tool.Id] = $LASTEXITCODE
        }
        Update-Path
        $missing = @(Get-Missing)
        if ($missing) {
            $details = @($missing | ForEach-Object {
                $code = $exitCodes[$_.Id]
                if ($null -ne $code -and $code -ne 0) { "$($_.Name) (code $code)" } else { $_.Name }
            })
            throw "Installation incomplète. Il manque : $($details -join ', ')."
        }
    }
    Start-Process (Find-Shell) -WindowStyle Hidden -ArgumentList '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSScriptRoot\Launch.ps1`""
}
catch { $null = [Windows.Forms.MessageBox]::Show("RelicBox n'a pas pu démarrer.`n`n$($_.Exception.Message)", 'RelicBox', 'OK', 'Error'); exit 1 }
