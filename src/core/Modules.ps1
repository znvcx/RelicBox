# Chargement et exécution des modules.

$script:ModuleScopes = @{}

function Get-RBModuleScope {
    param([Parameter(Mandatory)]$Module)
    $stamp = (Get-Item -LiteralPath $Module.Entry -ErrorAction Stop).LastWriteTimeUtc.Ticks
    $key = "$($Module.Id)|$($Module.Entry)|$stamp"
    if (-not $script:ModuleScopes.ContainsKey($key)) {
        $script:ModuleScopes[$key] = New-Module -Name "RelicBox.Module.$($Module.Id)" -ArgumentList $Module.Entry -ScriptBlock {
            param($Entry)
            $ErrorActionPreference = 'Stop'
            . $Entry
            Export-ModuleMember
        }
    }
    $script:ModuleScopes[$key]
}

function Get-RBModule {
    <# Lit et valide chaque module.json. Un module invalide est renvoyé avec IsValid = $false, sans bloquer les autres. #>
    param([string[]]$Path = @((Join-Path $script:RepoRoot 'modules'), (Get-RBUserModulePath)))
    $seen = @()
    $schema = Join-Path $script:RepoRoot 'schemas/module.schema.json'
    foreach ($folder in $Path | Where-Object { Test-Path -LiteralPath $_ } | ForEach-Object { Get-ChildItem -LiteralPath $_ -Directory | Where-Object { $_.Name -notmatch '^\..+\.(staging|backup)$' } | Sort-Object Name }) {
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
        if ($folder.Name -in $seen) { $errors += Get-RBText 'module.exists' $folder.Name }
        $seen += $folder.Name
        [pscustomobject]@{
            PSTypeName = 'RelicBox.Module'; IsBuiltIn = $folder.FullName.StartsWith((Join-Path $script:RepoRoot 'modules') + '\', [StringComparison]::OrdinalIgnoreCase)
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

function Invoke-RBModuleFunction {
    <# Exécute une fonction d'un module dans une portée isolée. Renvoie Output, Warnings et Error (textes expurgés), sans jamais lever d'erreur. #>
    param([Parameter(Mandatory)]$Module, [Parameter(Mandatory)][ValidateSet('Detect', 'Collect', 'Restore', 'Verify')][string]$Function, [hashtable]$Arguments = @{})
    $output = [Collections.Generic.List[object]]::new()
    $failure = $null
    try {
        $scope = Get-RBModuleScope $Module
        # Au fil de l'eau : si le module échoue en route, ce qu'il a déjà renvoyé est conservé.
        & $scope { param($Function, $Arguments) & $Function @Arguments } $Function $Arguments 3>&1 | ForEach-Object { $output.Add($_) }
    }
    catch { $failure = Protect-RBText $_.Exception.Message }
    [pscustomobject]@{
        Output   = @($output | Where-Object { $_ -isnot [Management.Automation.WarningRecord] })
        Warnings = @($output | Where-Object { $_ -is [Management.Automation.WarningRecord] } | ForEach-Object { Protect-RBText $_.Message })
        Error    = $failure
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
    $missing = @($manifest['requires'] | Where-Object {
            if (-not $_) { return $false }
            try { $null = Get-RBTool $_; $false }
            catch { -not (Get-Command $_ -CommandType Cmdlet, Function -ErrorAction Ignore) }
        })
    if ($missing -or ($manifest['minWindowsBuild'] -and $Context.Build -lt $manifest['minWindowsBuild'])) {
        $result.Status = 'unavailable'
        $result.Messages = @(Get-RBText 'module.unavailable' ($missing -join ', '))
        return $result
    }
    $run = Invoke-RBModuleFunction $Module 'Detect' @{ Context = $Context }
    if ($run.Error) { $result.Status = 'failed' } elseif ($run.Warnings) { $result.Status = 'partial' }
    $result.Messages = @($run.Warnings) + @($run.Error | Where-Object { $_ })
    $result.Items = @($run.Output | Where-Object { $_.PSTypeNames -contains 'RelicBox.Item' })
    $result.Claims = @($run.Output | Where-Object { $_.PSTypeNames -contains 'RelicBox.Claim' })
    $result
}
