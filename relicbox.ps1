#requires -Version 7.5
<#
.SYNOPSIS
RelicBox en ligne de commande.
.DESCRIPTION
analyser : inventorie le compte et enregistre le résultat en JSON. Ne modifie aucun réglage.
comparer : montre ce qui a changé entre deux inventaires (par défaut, les deux derniers).
modules  : liste les modules et leur validité.
cle      : crée la clé de récupération, à garder dans un gestionnaire de mots de passe.
choisir  : coche (-Inclure) ou décoche (-Exclure) des éléments ; -Oublier revient au choix par défaut.
sauvegarder : enregistre les éléments cochés dans une archive chiffrée (-Sortie : dossier ou fichier).
verifier    : contrôle une archive.
automatique : sauvegarde vers la destination configurée dans l'interface, avec notification (tâche planifiée).
nouveau-module : crée un module à partir du modèle (-Nom, et -Id facultatif).
restaurer   : montre la simulation, demande confirmation, puis restaure. -Simulation s'arrête après la simulation.
.EXAMPLE
./relicbox.ps1 analyser
.EXAMPLE
./relicbox.ps1 analyser -Module dotfiles, vscode -Sortie C:\Temp\test.inventory.json -Detail
.EXAMPLE
./relicbox.ps1 comparer -Reference ancien.json -Nouveau recent.json
.EXAMPLE
./relicbox.ps1 choisir -Inclure 'dotfiles:.ssh/*' -Exclure 'winget:Valve.Steam'
.EXAMPLE
./relicbox.ps1 sauvegarder -Sortie E:\Sauvegardes
.EXAMPLE
./relicbox.ps1 restaurer -Archive E:\Sauvegardes\2027-01-04_120000.relicbox.age -Element 'dotfiles:*', 'vscode:*' -Simulation
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][ValidateSet('analyser', 'comparer', 'modules', 'cle', 'choisir', 'sauvegarder', 'verifier', 'restaurer', 'automatique', 'nouveau-module', 'aide')][string]$Commande = 'aide',
    [string[]]$Module,
    [string]$Sortie,
    [string]$Reference,
    [string]$Nouveau,
    [string]$Archive,
    [string]$Nom,
    [string]$Id,
    [string[]]$Element = '*',
    [string[]]$Inclure = @(),
    [string[]]$Exclure = @(),
    [string[]]$Oublier = @(),
    [switch]$Simulation,
    [switch]$Remplacer,
    [switch]$Detail
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Import-Module (Join-Path $PSScriptRoot 'src/core/RelicBox.psd1') -Force -Global
trap {
    Write-Verbose $_.ScriptStackTrace
    [Console]::Error.WriteLine("$(Get-RBText 'cli.error') $(Protect-RBText $_.Exception.Message)")
    exit 1
}

$dataPath = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'RelicBox'
$inventoryPath = Join-Path $dataPath 'inventories'
if ($Commande -in 'sauvegarder', 'verifier', 'restaurer', 'automatique') { Set-RBLogPath (Join-Path $dataPath 'logs') }

function Select-Module {
    $all = @(Get-RBModule)
    if (-not $Module) { return $all }
    $unknown = @($Module | Where-Object { $_ -notin $all.Id })
    if ($unknown) { throw (Get-RBText 'cli.unknownModule' ($unknown -join ', ')) }
    $all | Where-Object Id -In $Module
}

function Set-PrivateClipboard([string]$Text) {
    # Ces formats demandent à Windows de ne garder le texte ni dans l'historique, ni dans le presse-papiers en ligne.
    Add-Type -AssemblyName System.Windows.Forms
    $data = [Windows.Forms.DataObject]::new()
    $data.SetText($Text)
    $data.SetData('ExcludeClipboardContentFromMonitorProcessing', [IO.MemoryStream]::new([byte[]](0, 0, 0, 0)))
    $data.SetData('CanIncludeInClipboardHistory', [IO.MemoryStream]::new([byte[]](0, 0, 0, 0)))
    $data.SetData('CanUploadToCloudClipboard', [IO.MemoryStream]::new([byte[]](0, 0, 0, 0)))
    [Windows.Forms.Clipboard]::SetDataObject($data, $true)
}

function Read-Secret([string]$Prompt) {
    # -MaskInput lit le clavier : avec une entrée redirigée, il attendrait sans fin.
    if ([Console]::IsInputRedirected) { [Console]::In.ReadLine() } else { Read-Host $Prompt -MaskInput }
}

function Read-Archive {
    if (-not $Archive) { throw (Get-RBText 'cli.archiveNeeded') }
    if (-not (Test-Path -LiteralPath $Archive)) { throw "$Archive ?" }
    $script:identity = Read-Secret (Get-RBText 'key.ask')
    $script:recipient = Get-RBRecipient $script:identity
    Open-RBArchive $Archive $script:identity
}

function Show-Progress([string]$Text) { Write-Progress -Activity 'RelicBox' -Status $Text }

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
        $modules = @(Select-Module)
        $config = Get-RBConfig $dataPath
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
                    '    [{0}] {1}{2}  {3}' -f $(if (Test-RBSelected $i.id $i.defaultSelected $config) { 'x' } else { ' ' }), $(if ($i.category -eq 'unclassified') { $i.path } else { $i.name }), $flag, (Format-Size $i['sizeBytes'])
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

    'cle' {
        $config = Get-RBConfig $dataPath
        if ($config.recipient -and -not $Remplacer) { throw (Get-RBText 'key.exists') }
        $key = New-RBRecoveryKey
        try {
            $copied = $false
            try { Set-PrivateClipboard $key; $copied = $true } catch { Write-Verbose "$_" }
            Get-RBText $(if ($copied) { 'key.intro' } else { 'key.introNoClipboard' }) | Out-Host
            "`n    $key`n" | Out-Host
            Get-RBText 'key.save' | Out-Host
            $null = Read-Host (Get-RBText 'key.pressEnter')
        }
        finally {
            # Presse-papiers vidé et écran effacé : la clé recollée vient forcément d'ailleurs.
            if ($copied) { try { [Windows.Forms.Clipboard]::Clear() } catch { Write-Verbose "$_" } }
            try { Clear-Host } catch { Write-Verbose "$_" }  # sortie redirigée : rien à effacer
            Write-Host "`e[3J" -NoNewline
        }
        $answer = Read-Secret (Get-RBText 'key.pasteBack')
        if ("$answer".Trim() -cne $key) { throw (Get-RBText 'key.mismatch') }
        $config.recipient = Get-RBRecipient $key
        # Une nouvelle clé n'ouvre pas l'ancien dépôt : il faudra relier la destination.
        $config.destination = $null
        Save-RBConfig $dataPath $config
        Get-RBText 'key.confirmed'
    }

    'choisir' {
        $config = Get-RBConfig $dataPath
        $touched = $Inclure + $Exclure + $Oublier
        $config.include = @(@($config.include | Where-Object { $_ -notin $touched }) + $Inclure | Select-Object -Unique)
        $config.exclude = @(@($config.exclude | Where-Object { $_ -notin $touched }) + $Exclure | Select-Object -Unique)
        if ($touched) { Save-RBConfig $dataPath $config }
        Get-RBText 'cli.choices' ($config.include -join ', ') ($config.exclude -join ', ')
    }

    'sauvegarder' {
        if (-not $Sortie) { $Sortie = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'RelicBox' }
        $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Sortie)
        if ($target -notlike '*.relicbox.age') { $target = Join-Path $target "$([DateTime]::Now.ToString('yyyy-MM-dd_HHmmss')).relicbox.age" }
        $result = New-RBBackup -Module @(Select-Module) -Config (Get-RBConfig $dataPath) -ProfileId (Get-RBProfileId $dataPath) -Path $target -OnProgress { param($t) Show-Progress $t }
        Write-Progress -Activity 'RelicBox' -Completed
        foreach ($m in $result.Modules | Where-Object { $_.status -ne 'ok' }) { Write-Warning ('{0} ({1}) {2}' -f $m.id, (Get-RBText "status.$($m.status)"), ($m['messages'] -join ' ; ')) }
        foreach ($f in $result.Unreadable) { Write-Warning (Get-RBText 'cli.unreadable' $f) }
        $status = if ($result.Status -eq 'complete') { 'ok' } else { Get-RBText 'status.partial' }
        Get-RBText 'cli.backupDone' $status $result.Items $result.Files (Format-Size (Get-Item -LiteralPath $target).Length)
        $target
    }

    'automatique' {
        $outcome = Invoke-RBAutomatic $dataPath
        if ($outcome) { Show-RBNotification $outcome.Text -Failure:$outcome.Failure; $outcome.Text }
    }

    'nouveau-module' {
        if (-not $Id) { $Id = ($Nom.Normalize('FormD') -replace '\p{M}' -replace '[^A-Za-z0-9]+', '-').Trim('-').ToLowerInvariant() }
        New-RBModuleFromTemplate -Id $Id -Name $Nom
    }

    'verifier' {
        $opened = Read-Archive
        $m = $opened.Manifest
        Get-RBText 'cli.archiveValid' $m.createdAt $m.machine.name @($m.modules | ForEach-Object { $_.items }).Count $opened.Files.Count
    }

    'restaurer' {
        $modules = @(Get-RBModule)
        $filter = if ($Module) { $null = Select-Module; @($Module | ForEach-Object { "${_}:*" }) } else { $Element }
        $opened = Read-Archive
        $context = New-RBRestoreContext $opened
        $plan = @(New-RBRestorePlan $opened $modules $context -Include $filter)

        "`n$(Get-RBText 'cli.planTitle')"
        foreach ($group in $plan | Group-Object Kind) {
            $shown = @($group.Group | Where-Object { $Detail -or $_.State -ne 'same' })
            if (-not $shown) { continue }
            "`n$(Get-RBText "kind.$($group.Name)")"
            foreach ($o in $shown) { '  {0,-14} {1}' -f (Get-RBText "state.$($o.State)"), $o.Label }
        }
        $count = { param($State) @($plan | Where-Object State -EQ $State).Count }
        "`n$(Get-RBText 'cli.planCounts' (& $count 'create') (& $count 'replace') (& $count 'same') (& $count 'todo'))"
        if ($Simulation) { return }
        if (-not ($plan | Where-Object State -In 'create', 'replace')) { return Get-RBText 'cli.nothingToDo' }

        Get-RBText 'cli.closeApps'
        if ((Read-Host (Get-RBText 'cli.confirm')).Trim() -ne 'oui') { return Get-RBText 'cli.cancelled' }
        Get-RBText 'cli.restorePoint'
        if (-not (New-RBRestorePoint) -and (Read-Host (Get-RBText 'cli.noRestorePoint')).Trim() -ne 'oui') { return Get-RBText 'cli.cancelled' }

        # Sur un nouveau compte, la clé qui vient d'ouvrir l'archive sert aussi aux prochaines sauvegardes.
        $config = Get-RBConfig $dataPath
        if (-not $config.recipient) { $config.recipient = $recipient; Save-RBConfig $dataPath $config }
        $stamp = [DateTime]::Now.ToString('yyyy-MM-dd_HHmmss')
        $undo = New-RBUndoArchive $plan $context $recipient (Get-RBProfileId $dataPath) (Join-Path $dataPath "undo/$stamp.relicbox.age")
        if ($undo) { Get-RBText 'cli.undoSaved' $undo.Path }

        $rows = @(Invoke-RBRestore $plan $opened $identity $modules $context -OnProgress { param($t) Show-Progress $t })
        Write-Progress -Activity 'RelicBox' -Completed
        foreach ($group in $rows | Group-Object Result) {
            "`n$(Get-RBText "result.$($group.Name)") : $($group.Count)"
            if ($group.Name -in 'failed', 'manual') { foreach ($r in $group.Group) { "  $($r.Label)$(if ($r.Message) { " — $($r.Message)" })" } }
        }
        $missing = @(Test-RBRestore $opened $modules $context -Include $filter | Where-Object Status -EQ 'missing')
        if ($missing) { Write-Warning (Get-RBText 'cli.notInPlace' ($missing.ItemId -join ', ')) }
        $report = Join-Path $dataPath "reports/$stamp.json"
        $null = New-Item -ItemType Directory -Path (Split-Path $report) -Force
        [ordered]@{ archive = $opened.Path; operations = $rows; missing = @($missing.ItemId) } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $report -Encoding utf8NoBOM
        "`n$(Get-RBText 'cli.report' $report)"
        Get-RBText 'cli.signOut'
    }
}
