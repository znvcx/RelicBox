# Restauration : simulation, copie d'annulation, exécution, vérification.

function New-RBRestoreContext {
    <# Contexte du compte courant, complété par ce que contient l'archive. #>
    param([Parameter(Mandatory)]$Archive, $Context = (New-RBContext))
    $Context | Select-Object * | Add-Member -PassThru -NotePropertyMembers @{ SourceRoots = $Archive.Manifest.roots; ArchiveFiles = $Archive.Files }
}

function New-RBRestorePlan {
    <#
    .SYNOPSIS
    Simulation : renvoie toutes les opérations prévues, sans rien modifier.
    .PARAMETER Include
    Identifiants d'éléments à restaurer, « * » accepté.
    #>
    param([Parameter(Mandatory)]$Archive, [Parameter(Mandatory)][object[]]$Module, [Parameter(Mandatory)]$Context, [string[]]$Include = '*')
    foreach ($saved in $Archive.Manifest.modules) {
        $items = @($saved.items | Where-Object { $id = $_.id; $Include | Where-Object { $id -like $_ } })
        if (-not $items) { continue }
        if ($saved.id -in $script:UndoModule, $script:LooseModule) {
            foreach ($item in $items) { Get-RBStandardOperations $Context $item | ForEach-Object { $_.Module = $saved.id; $_ } }
            continue
        }
        $problem = $null
        $m = $Module | Where-Object { $_.Id -eq $saved.id -and $_.IsValid }
        if (-not $m) { $problem = Get-RBText 'restore.moduleMissing' $saved.id }
        elseif ($saved.dataVersion -gt $m.Manifest.dataVersion) { $problem = Get-RBText 'restore.moduleTooOld' $saved.id }
        $operations = @()
        if (-not $problem) {
            $run = Invoke-RBModuleFunction $m 'Restore' @{ Context = $Context; Phase = 'Plan'; Items = $items }
            $operations = @($run.Output | Where-Object { $_.PSTypeNames -contains 'RelicBox.Operation' })
            $problem = $run.Error
            foreach ($operation in $operations) {
                if ($operation.Kind -notin $m.Manifest.operations) {
                    $operations = @()
                    $problem = Get-RBText 'restore.operationRefused' $operation.Kind $saved.id
                    break
                }
                $operation.Module = $saved.id
            }
        }
        $operations
        if ($problem) {
            $operation = New-RBOperation manual @{ id = "$($saved.id):*"; name = $saved.id } $problem
            $operation.Module = $saved.id
            $operation
        }
    }
}

function New-RBUndoArchive {
    <# Copie chiffrée de tout ce que le plan va remplacer. Se restaure comme une archive ordinaire. Renvoie $null s'il n'y a rien à remplacer. #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan, [Parameter(Mandatory)]$Context, [Parameter(Mandatory)][string]$Recipient,
        [Parameter(Mandatory)][string]$ProfileId, [Parameter(Mandatory)][string]$Path)
    $files = [ordered]@{}
    $items = foreach ($operation in $Plan | Where-Object State -EQ 'replace') {
        $entry = switch ($operation.Kind) {
            'file.write' {
                $files[$operation.Data.target] = Resolve-RBPortablePath $operation.Data.target $Context.Roots
                [ordered]@{ type = 'file'; path = $operation.Data.target }
            }
            { $_ -in 'registry.set', 'env.set' } {
                New-RBRegistryEntry $Context ($operation.Data.key -replace '^HKCU\\') -Name ([WildcardPattern]::Escape($operation.Data.name))
            }
        }
        if ($entry) { [ordered]@{ id = $operation.ItemId; name = $operation.ItemName; sensitive = $true; entries = @($entry) } }
    }
    if (-not $items) { return }
    $manifest = New-RBManifest $ProfileId $Context
    $manifest.modules = @([ordered]@{ id = $script:UndoModule; version = $script:CoreVersion; dataVersion = 1; status = 'ok'; items = @($items) })
    $result = Write-RBArchive $manifest $files $Recipient $Path
    if ($result.Unreadable) { throw (Get-RBText 'restore.undoIncomplete' ($result.Unreadable -join ', ')) }
    $result
}

function New-RBRestorePoint {
    <# Point de restauration Windows, avec élévation. Ne touche qu'à la machine, jamais au profil. Renvoie $true si réussi. #>
    $command = 'try { Checkpoint-Computer -Description RelicBox -RestorePointType MODIFY_SETTINGS -ErrorAction Stop -WarningAction Stop; exit 0 } catch { exit 1 }'
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($command))
    try {
        $process = Start-Process (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -Verb RunAs -WindowStyle Hidden -Wait -PassThru `
            -ArgumentList '-NoProfile', '-EncodedCommand', $encoded -ErrorAction Stop
        $process.ExitCode -eq 0
    }
    catch { $false }
}

function Install-RBPackage {
    param([Parameter(Mandatory)][string]$Id)
    if ($Id -notmatch '^[\w][\w.+-]*$') { throw (Get-RBText 'restore.packageRefused' $Id) }
    $result = Invoke-RBTool 'winget' @('install', '--id', $Id, '--exact', '--source', 'winget', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($result.ExitCode -ne 0) { throw (Get-RBText 'restore.wingetFailed' $Id ('0x{0:X8}' -f $result.ExitCode)) }
}

function Set-RBRegistryValue {
    param([Parameter(Mandatory)]$Context, [Parameter(Mandatory)]$Data)
    $path = Get-RBRegistryPath $Context $Data.key
    # Sans le test, New-Item -Force viderait une clé existante.
    if (-not (Test-Path -LiteralPath $path)) { $null = New-Item -Path $path -Force -ErrorAction Stop }
    $value = ConvertTo-RBRegistryData $Data.kind $Data.data
    [Microsoft.Win32.Registry]::SetValue((Get-Item -LiteralPath $path).Name, $Data.name, $value, [Microsoft.Win32.RegistryValueKind]$Data.kind)
}

function Write-RBRestoredFile {
    <# Écrit à côté, contrôle l'empreinte, puis remplace d'un coup : jamais de fichier à moitié écrit. #>
    param([Parameter(Mandatory)][IO.Stream]$Content, [Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Sha256, [DateTimeOffset]$Modified)
    $folder = Split-Path $Path
    $null = New-Item -ItemType Directory -Path $folder -Force -ErrorAction Stop
    $temporary = Join-Path $folder "$([IO.Path]::GetRandomFileName()).relicbox-tmp"
    $output = [IO.File]::Open($temporary, [IO.FileMode]::CreateNew)
    try {
        try { $Content.CopyTo($output) } finally { $output.Dispose() }
        if ((Get-FileHash -LiteralPath $temporary -Algorithm SHA256 -ErrorAction Stop).Hash -ne $Sha256) { throw (Get-RBText 'archive.damaged' $Path) }
        [IO.File]::SetLastWriteTimeUtc($temporary, $Modified.UtcDateTime)
        [IO.File]::Move($temporary, $Path, $true)
    }
    finally { if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force } }
}

function Invoke-RBRestore {
    <#
    .SYNOPSIS
    Exécute un plan : logiciels, puis fichiers, registre, variables, actions des modules. Une erreur n'arrête pas la suite.
    .OUTPUTS
    Une ligne par opération, avec Result : done, skipped, failed ou manual.
    #>
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan, [Parameter(Mandatory)]$Archive, [string]$Identity,
        [Parameter(Mandatory)][object[]]$Module, [Parameter(Mandatory)]$Context, [scriptblock]$OnProgress)
    $rows = [Collections.Generic.List[object]]::new()
    $record = {
        param($Operation, $Result, $Message)
        $text = if ($Message) { Protect-RBText "$Message" }
        $rows.Add([pscustomobject]@{ Module = $Operation.Module; ItemId = $Operation.ItemId; Name = $Operation.ItemName; Kind = $Operation.Kind; Label = $Operation.Label; Result = $Result; Message = $text })
        Write-RBLog 'restore.operation' @{ item = $Operation.ItemId; kind = $Operation.Kind; result = $Result; message = "$text" }
    }
    $todo = @(foreach ($operation in $Plan) {
            if ($operation.Kind -eq 'manual') { & $record $operation 'manual' }
            elseif ($operation.State -eq 'same') { & $record $operation 'skipped' }
            elseif ($operation.NeedsAdmin -and -not $Context.IsAdmin) { & $record $operation 'manual' (Get-RBText 'restore.needsAdmin') }
            else { $operation }
        })
    $attempt = {
        param($Operation, [scriptblock]$Action)
        if ($OnProgress) { & $OnProgress $Operation.Label }
        try { $null = & $Action; & $record $Operation 'done' } catch { & $record $Operation 'failed' $_.Exception.Message }
    }

    $packages = @($todo | Where-Object Kind -EQ 'package.install')
    foreach ($operation in $packages) { & $attempt $operation { Install-RBPackage $operation.Data.id } }
    if ($packages) {
        # Les logiciels qui viennent d'être installés ne sont pas encore dans le PATH de ce processus.
        Update-RBPath
    }

    $files = @{}
    foreach ($operation in $todo | Where-Object Kind -EQ 'file.write') {
        if (-not $files.ContainsKey($operation.Data.source)) { $files[$operation.Data.source] = @() }
        $files[$operation.Data.source] += $operation
    }
    if ($files.Count) {
        $written = [Collections.Generic.HashSet[string]]::new()
        $readError = $null
        try {
            Read-RBSourceStream $Archive $Identity {
                param($Name, $Content, $Modified)
                # Deux éléments peuvent partager un fichier (menu Démarrer et Démarrage). Le flux ne se lit qu'une fois :
                # les écritures suivantes partent du fichier déjà restauré.
                $first = $null
                foreach ($operation in $files[$Name]) {
                    if (-not $operation) { continue }
                    & $attempt $operation {
                        $target = Resolve-RBPortablePath $operation.Data.target $Context.Roots
                        if ($target -eq $first) { return }
                        $source = if ($first) { [IO.File]::OpenRead($first) } else { $Content }
                        try { Write-RBRestoredFile $source $target $operation.Data.sha256 $Modified } finally { if ($first) { $source.Dispose() } }
                    }
                    if (-not $first -and $rows[-1].Result -eq 'done') { $first = Resolve-RBPortablePath $operation.Data.target $Context.Roots }
                    $null = $written.Add($Name)
                }
            }
        }
        catch {
            $readError = $_.Exception.Message
        }
        foreach ($name in $files.Keys | Where-Object { -not $written.Contains($_) }) {
            $message = if ($readError) { $readError } else { Get-RBText 'restore.fileMissing' $name }
            foreach ($operation in $files[$name]) { & $record $operation 'failed' $message }
        }
    }

    foreach ($operation in $todo | Where-Object Kind -EQ 'registry.set') { & $attempt $operation { Set-RBRegistryValue $Context $operation.Data } }
    $variables = @($todo | Where-Object Kind -EQ 'env.set')
    foreach ($operation in $variables) { & $attempt $operation { Set-RBRegistryValue $Context $operation.Data } }
    # Supprimer une variable inexistante suffit à prévenir les programmes ouverts que l'environnement a changé.
    if ($variables -and $Context.Hkcu -eq 'HKCU:') { [Environment]::SetEnvironmentVariable('RELICBOX_REFRESH', $null, 'User') }

    foreach ($operation in $todo | Where-Object Kind -EQ 'module.action') {
        & $attempt $operation {
            $m = $Module | Where-Object Id -EQ $operation.Module
            $run = Invoke-RBModuleFunction $m 'Restore' @{ Context = $Context; Phase = 'Apply'; Operation = $operation }
            if ($run.Error) { throw $run.Error }
        }
    }
    $rows
}

function Test-RBRestore {
    <# Demande à chaque module (Verify) si ses éléments sont en place : ok, missing ou manual. #>
    param([Parameter(Mandatory)]$Archive, [Parameter(Mandatory)][object[]]$Module, [Parameter(Mandatory)]$Context, [string[]]$Include = '*')
    foreach ($saved in $Archive.Manifest.modules) {
        $items = @($saved.items | Where-Object { $id = $_.id; $Include | Where-Object { $id -like $_ } })
        if (-not $items) { continue }
        if ($saved.id -in $script:UndoModule, $script:LooseModule) {
            $items | ForEach-Object { Get-RBStandardOperations $Context $_ } | ConvertTo-RBVerification
            continue
        }
        $m = $Module | Where-Object { $_.Id -eq $saved.id -and $_.IsValid }
        if (-not $m) { continue }
        $run = Invoke-RBModuleFunction $m 'Verify' @{ Context = $Context; Items = $items }
        $run.Output | Where-Object { $_.PSTypeNames -contains 'RelicBox.Verification' }
    }
}
