#requires -Version 7.5
<#
.SYNOPSIS
RelicBox en ligne de commande.
.DESCRIPTION
analyser : inventorie le compte et enregistre le résultat en JSON. Ne modifie aucun réglage.
comparer : montre ce qui a changé entre deux inventaires (par défaut, les deux derniers).
modules  : liste les modules et leur validité.
.EXAMPLE
./relicbox.ps1 analyser
.EXAMPLE
./relicbox.ps1 analyser -Module dotfiles, vscode -Sortie C:\Temp\test.inventory.json -Detail
.EXAMPLE
./relicbox.ps1 comparer -Reference ancien.json -Nouveau recent.json
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][ValidateSet('analyser', 'comparer', 'modules', 'aide')][string]$Commande = 'aide',
    [string[]]$Module,
    [string]$Sortie,
    [string]$Reference,
    [string]$Nouveau,
    [switch]$Detail
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Import-Module (Join-Path $PSScriptRoot 'src/core/RelicBox.psd1') -Force -Global

$dataPath = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'RelicBox'
$inventoryPath = Join-Path $dataPath 'inventories'

function Format-Size([AllowNull()]$Bytes) {
    if (-not $Bytes) { return '' }
    if ($Bytes -ge 1GB) { return '{0:N1} Go' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} Mo' -f ($Bytes / 1MB) }
    '{0:N1} Ko' -f ($Bytes / 1KB)
}

switch ($Commande) {
    'aide' { Get-Help $PSCommandPath -Detailed }

    'modules' {
        Get-RBModule | ForEach-Object {
            $m = $_
            [pscustomobject]@{
                Id = $m.Id
                Nom = if ($m.Manifest) { Get-RBLocalized $m.Manifest.name }
                Version = $m.Manifest?.version
                Valide = $m.IsValid
                Erreurs = $m.Errors -join ' ; '
            }
        } | Format-Table -AutoSize -Wrap
    }

    'analyser' {
        $modules = @(Get-RBModule)
        if ($Module) {
            $unknown = @($Module | Where-Object { $_ -notin $modules.Id })
            if ($unknown) { throw (Get-RBText 'cli.unknownModule' ($unknown -join ', ')) }
            $modules = @($modules | Where-Object Id -In $Module)
        }
        # Une analyse limitée à quelques modules ne peut pas dire ce qui reste à classer.
        $inventory = New-RBInventory -Module $modules -ProfileId (Get-RBProfileId $dataPath) -SkipUnclassified:([bool]$Module) `
            -OnProgress { param($Id) Write-Progress -Activity 'RelicBox' -Status (Get-RBText 'cli.analyzing' $Id) }
        Write-Progress -Activity 'RelicBox' -Completed

        foreach ($group in $inventory.items | Group-Object { $_.category }) {
            $size = ($group.Group | ForEach-Object { $_['sizeBytes'] } | Measure-Object -Sum).Sum
            '{0,-28} {1,5}   {2}' -f (Get-RBText "category.$($group.Name)"), $group.Count, (Format-Size $size)
            if ($Detail) {
                foreach ($i in $group.Group) {
                    $flag = if ($i.sensitive) { " [$(Get-RBText 'cli.sensitive')]" }
                    '    [{0}] {1}{2}  {3}' -f $(if ($i.defaultSelected) { 'x' } else { ' ' }), $(if ($i.category -eq 'unclassified') { $i.path } else { $i.name }), $flag, (Format-Size $i['sizeBytes'])
                }
            }
        }
        foreach ($m in $inventory.modules | Where-Object { $_.status -ne 'ok' }) {
            Write-Warning ('{0} ({1}) {2}' -f $m.id, (Get-RBText "status.$($m.status)"), ($m['messages'] -join ' ; '))
        }
        Get-RBText 'cli.summary' $inventory.items.Count @($inventory.items | Where-Object { $_.sensitive }).Count `
            @($inventory.items | Where-Object { $_.category -eq 'unclassified' }).Count
        # Les analyses partielles restent à part, pour ne pas fausser « comparer ».
        if (-not $Sortie) {
            $name = "$([DateTime]::Now.ToString('yyyy-MM-dd_HHmmss'))$(if ($Module) { '.partiel' }).inventory.json"
            $Sortie = Join-Path $inventoryPath $name
        }
        $Sortie = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Sortie)
        Export-RBInventory $inventory $Sortie
        Get-RBText 'cli.saved' $Sortie
    }

    'comparer' {
        $saved = @(Get-ChildItem -Path $inventoryPath -Filter '*.inventory.json' -ErrorAction Ignore |
            Where-Object Name -NotLike '*.partiel.*' | Sort-Object Name | ForEach-Object FullName)
        if (-not $Nouveau -and $saved) { $Nouveau = $saved[-1] }
        if (-not $Reference) { $Reference = $saved | Where-Object { $_ -ne $Nouveau } | Select-Object -Last 1 }
        if (-not $Reference -or -not $Nouveau) { throw (Get-RBText 'cli.needTwo') }
        $changes = @(Compare-RBInventory (Import-RBInventory $Reference) (Import-RBInventory $Nouveau))
        if (-not $changes) { Get-RBText 'cli.noChange' }
        foreach ($c in $changes) { '{0,-12} {1}  ({2})' -f (Get-RBText "change.$($c.Change)"), $c.Name, $c.Id }
    }
}
