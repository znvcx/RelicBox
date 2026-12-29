# Chargement et exécution des modules.

function Get-RBModule {
    <# Lit et valide chaque module.json. Un module invalide est renvoyé avec IsValid = $false, sans bloquer les autres. #>
    param([string]$Path = (Join-Path $script:RepoRoot 'modules'))
    $schema = Join-Path $script:RepoRoot 'schemas/module.schema.json'
    foreach ($folder in Get-ChildItem -LiteralPath $Path -Directory | Sort-Object Name) {
        $errors = @()
        $manifest = $null
        $entry = $null
        try {
            $json = Get-Content -LiteralPath (Join-Path $folder.FullName 'module.json') -Raw -ErrorAction Stop
            $schemaErrors = $null
            if (Test-Json -Json $json -SchemaFile $schema -ErrorAction SilentlyContinue -ErrorVariable schemaErrors) {
                $manifest = $json | ConvertFrom-Json -AsHashtable
                if ($manifest.id -ne $folder.Name) { $errors += Get-RBText 'module.idMismatch' $manifest.id $folder.Name }
                if ([version]$manifest.minCoreVersion -gt [version]$script:CoreVersion) {
                    $errors += Get-RBText 'module.coreTooOld' $manifest.minCoreVersion
                }
                $entry = Join-Path $folder.FullName ($manifest['entry'] ?? 'module.ps1')
                if (-not (Test-Path -LiteralPath $entry)) { $errors += Get-RBText 'module.entryMissing' $entry }
            }
            else { $errors += @($schemaErrors | ForEach-Object { $_.Exception.Message }) }
        }
        catch { $errors += $_.Exception.Message }
        [pscustomobject]@{
            PSTypeName = 'RelicBox.Module'
            Id = $folder.Name; Path = $folder.FullName; Entry = $entry; Manifest = $manifest
            IsValid = $errors.Count -eq 0; Errors = $errors
        }
    }
}

function New-RBContext {
    <# Tout ce qu'un module doit savoir du compte. Les tests remplacent Roots et Hkcu. #>
    param([System.Collections.IDictionary]$Roots = (Get-RBRoots), [string]$Hkcu = 'HKCU:')
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    [pscustomobject]@{
        PSTypeName = 'RelicBox.Context'
        Roots      = $Roots
        Hkcu       = $Hkcu
        IsAdmin    = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
        Build      = [Environment]::OSVersion.Version.Build
    }
}

function Invoke-RBDetect {
    <# Exécute Detect dans une portée isolée. Une erreur ne touche que le module concerné. #>
    param([Parameter(Mandatory)]$Module, [Parameter(Mandatory)]$Context)
    $result = [pscustomobject]@{ Id = $Module.Id; Version = '0.0.0'; Status = 'ok'; Messages = @(); Items = @(); Claims = @() }
    if (-not $Module.IsValid) {
        $result.Status = 'failed'
        $result.Messages = @($Module.Errors | ForEach-Object { Protect-RBText $_ })
        return $result
    }
    $manifest = $Module.Manifest
    $result.Version = $manifest.version
    if ($manifest.admin.detect -eq 'always' -and -not $Context.IsAdmin) {
        $result.Status = 'needsAdmin'
        $result.Messages = @(Get-RBText 'module.needsAdmin')
        return $result
    }
    $missing = @($manifest['requires'] | Where-Object { $_ -and -not (Get-Command $_ -ErrorAction Ignore) })
    if ($missing -or ($manifest['minWindowsBuild'] -and $Context.Build -lt $manifest['minWindowsBuild'])) {
        $result.Status = 'unavailable'
        $result.Messages = @(Get-RBText 'module.unavailable' ($missing -join ', '))
        return $result
    }
    $output = [Collections.Generic.List[object]]::new()
    try {
        $scope = New-Module -Name "RelicBox.Module.$($Module.Id)" -ArgumentList $Module.Entry -ScriptBlock {
            param($Entry)
            $ErrorActionPreference = 'Stop'
            . $Entry
            Export-ModuleMember
        }
        # Au fil de l'eau : si le module échoue en route, ce qu'il a déjà trouvé est conservé.
        & $scope { param($Context) Detect -Context $Context } $Context 3>&1 | ForEach-Object { $output.Add($_) }
    }
    catch {
        $result.Status = 'failed'
        $result.Messages += Protect-RBText $_.Exception.Message
    }
    foreach ($entry in $output) {
        if ($entry -is [Management.Automation.WarningRecord]) {
            if ($result.Status -eq 'ok') { $result.Status = 'partial' }
            $result.Messages += Protect-RBText $entry.Message
        }
        elseif ($entry.PSTypeNames -contains 'RelicBox.Item') { $result.Items += $entry }
        elseif ($entry.PSTypeNames -contains 'RelicBox.Claim') { $result.Claims += $entry }
    }
    $result
}
