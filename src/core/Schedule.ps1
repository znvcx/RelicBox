# Sauvegarde automatique : exécution, tâche planifiée, notification.

$script:TaskName = 'RelicBox - sauvegarde automatique'

function Get-RBState {
    <# Mémoire entre deux exécutions : éléments déjà vus, dernière sauvegarde, dernier entretien. #>
    param([Parameter(Mandatory)][string]$DataPath)
    $file = Join-Path $DataPath 'state.json'
    $state = if (Test-Path -LiteralPath $file) { Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable -DateKind String } else { @{} }
    foreach ($key in 'known', 'lastBackup', 'lastBackupLocation', 'lastStatus', 'lastProblems', 'lastMaintenance', 'lastError') { if (-not $state.ContainsKey($key)) { $state[$key] = $null } }
    $state
}

function Save-RBState {
    param([Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)][hashtable]$State)
    $null = Write-RBTextFileAtomic -Path (Join-Path $DataPath 'state.json') -Content ($State | ConvertTo-Json)
}

function Test-RBOlderThan {
    param([AllowNull()][string]$Date, [Parameter(Mandatory)][timespan]$Age)
    -not $Date -or [DateTime]::UtcNow - [DateTime]::Parse($Date, [cultureinfo]::InvariantCulture, 'AdjustToUniversal, AssumeUniversal') -gt $Age
}

function Invoke-RBLocked {
    <# Exécute une opération en exclusivité (sauvegarde ou restauration). Le fichier verrou disparaît avec le processus. #>
    param([Parameter(Mandatory)][string]$DataPath, [Parameter(Mandatory)][scriptblock]$Action)
    $null = New-Item -ItemType Directory -Path $DataPath -Force
    try { $lock = [IO.FileStream]::new((Join-Path $DataPath 'backup.lock'), 'OpenOrCreate', 'ReadWrite', 'None', 1, 'DeleteOnClose') }
    catch { throw (Get-RBText 'backup.alreadyRunning') }
    try { & $Action }
    finally { $lock.Dispose() }
}

function Invoke-RBRepositoryBackup {
    <#
    .SYNOPSIS
    Sauvegarde vers la destination configurée, puis entretien. Une seule exécution à la fois.
    .PARAMETER Automatic
    Si le tri automatique a été validé, il est refait : les nouveautés utiles sont ajoutées, et signalées dans NewItems.
    Sinon, les éléments jamais vus ne sont pas sauvegardés, seulement signalés dans NewItems.
    #>
    param([Parameter(Mandatory)][string]$DataPath, [switch]$Automatic, $Context = (New-RBContext), [object[]]$Module = @(Get-RBModule), $Repository, [scriptblock]$OnProgress)
    $config = Get-RBConfig $DataPath
    if (-not $config.destination) { throw (Get-RBText 'repo.noDestination') }
    if (-not $Repository) { $Repository = New-RBRepository $config.destination $DataPath }
    Invoke-RBLocked $DataPath {
        # Un support débranché ne doit pas être recréé ailleurs.
        if ($Repository.Location -notlike 'rclone:*' -and -not (Test-Path -LiteralPath $Repository.Location)) { throw (Get-RBText 'repo.unreachable' $Repository.Location) }
        $state = Get-RBState $DataPath
        $profileId = Get-RBProfileId $DataPath
        $sorted = $Automatic -and $config.sorted
        $detections = @{}
        if ($sorted) {
            if ($OnProgress) { & $OnProgress (Get-RBText 'ui.triage.running') }
            $config = Resolve-RBSelection $config $Module $profileId $Context -Detections $detections
        }
        $known = if ($Automatic -and -not $sorted -and $state.known) { [string[]]$state.known }
        $result = New-RBBackup -Module $Module -Config $config -ProfileId $profileId -Repository $Repository -Context $Context -Known $known -OnProgress $OnProgress -Detections $detections
        if ($sorted -and $state.known) { $result.NewItems = @($result.Modules | Where-Object { $_.id -ne $script:LooseModule } | ForEach-Object { $_.items } | ForEach-Object { $_.id } | Where-Object { $_ -notin $state.known }) }
        if (-not $known) {
            $failedModules = @($result.Modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { $_.id })
            $kept = if ($failedModules -and $state.known) {
                @($state.known | Where-Object { ($_ -split ':', 2)[0] -in $failedModules })
            } else { @() }
            $state.known = @(@($result.Detected) + $kept | Select-Object -Unique)
        }
        $state.lastBackup = [DateTime]::UtcNow.ToString('o')
        $state.lastBackupLocation = $Repository.Location
        $state.lastStatus = $result.Status
        $state.lastProblems = @(@($result.Unreadable) + @($result.Modules | Where-Object { $_.status -ne 'ok' } | ForEach-Object { "$($_.id) : $($_['messages'] -join ' ')" }) | Where-Object { $_ })
        if (-not $state.lastProblems.Count) { $state.lastProblems = $null }
        $state.lastError = $null
        Save-RBState $DataPath $state
        if ($OnProgress) { & $OnProgress (Get-RBText 'backup.maintenance') }
        $full = Test-RBOlderThan $state.lastMaintenance ([timespan]::FromDays(7))
        $maintenanceError = $null
        try {
            Invoke-RBMaintenance $Repository $profileId $config.retention -Full:$full
            if ($full) { $state.lastMaintenance = [DateTime]::UtcNow.ToString('o'); Save-RBState $DataPath $state }
        }
        catch {
            $maintenanceError = Protect-RBText $_.Exception.Message
            Write-RBLog 'backup.maintenanceFailed' @{ message = $maintenanceError }
        }
        $result | Add-Member -NotePropertyName MaintenanceError -NotePropertyValue $maintenanceError -Force
        $result
    }
}

function Invoke-RBAutomatic {
    <# Point d'entrée de la tâche planifiée. Renvoie le texte à notifier, ou rien si une sauvegarde vient d'avoir lieu. #>
    param([Parameter(Mandatory)][string]$DataPath, [hashtable]$Arguments = @{})
    try {
        $state = Get-RBState $DataPath
        $config = Get-RBConfig $DataPath
        $destination = $config.destination
        $sameRepo = -not $state.lastBackupLocation -or $state.lastBackupLocation -eq $destination
        if ($sameRepo -and -not (Test-RBOlderThan $state.lastBackup ([timespan]::FromHours(1)))) { return }
        $result = Invoke-RBRepositoryBackup -DataPath $DataPath -Automatic @Arguments
        $text = Get-RBText $(if ($result.Status -eq 'complete') { 'auto.done' } else { 'auto.partial' }) $result.Items
        if ($result.NewItems) { $text += ' ' + (Get-RBText $(if ($config.sorted) { 'auto.addedItems' } else { 'auto.newItems' }) $result.NewItems.Count) }
        if ($result.PSObject.Properties['MaintenanceError'] -and $result.MaintenanceError) { $text += ' ' + (Get-RBText 'auto.maintenanceFailed' $result.MaintenanceError) }
        [pscustomobject]@{ Text = $text; Failure = $false }
    }
    catch {
        $message = Protect-RBText $_.Exception.Message
        Write-RBLog 'backup.failed' @{ message = $message }
        try {
            $state = Get-RBState $DataPath
            $state.lastError = $message
            Save-RBState $DataPath $state
        }
        catch {
            Write-RBLog 'state.writeFailed' @{ message = (Protect-RBText $_.Exception.Message) }
        }
        [pscustomobject]@{ Text = (Get-RBText 'auto.failed' $message); Failure = $true }
    }
}

function New-RBScheduleDefinition {
    <# Prépare la tâche sans l'enregistrer. Compte courant, sans élévation, fenêtre masquée. #>
    param([string]$Time, [switch]$AtLogOn)
    $alias = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Microsoft\WindowsApps\pwsh.exe'
    $shell = if (Test-Path -LiteralPath $alias) { $alias } else { [Environment]::ProcessPath }
    $arguments = "--headless `"$shell`" -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $script:RepoRoot 'relicbox.ps1')`" automatique"
    $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    $triggers = @(
        if ($Time) { New-ScheduledTaskTrigger -Daily -At ([DateTime]::ParseExact($Time, 'HH:mm', [cultureinfo]::InvariantCulture)) }
        if ($AtLogOn) { $t = New-ScheduledTaskTrigger -AtLogOn -User $user; $t.Delay = 'PT2M'; $t }
    )
    @{
        Action    = New-ScheduledTaskAction -Execute (Join-Path $env:SystemRoot 'System32\conhost.exe') -Argument $arguments
        Trigger   = $triggers
        Settings  = New-ScheduledTaskSettingsSet -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -MultipleInstances IgnoreNew -ExecutionTimeLimit ([timespan]::FromHours(3))
        Principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    }
}

function Get-RBStartupShortcut { Join-Path ([Environment]::GetFolderPath('Startup')) 'RelicBox.lnk' }

function Set-RBSchedule {
    <#
    .SYNOPSIS
    Crée, remplace ou supprime la planification. À n'appeler qu'après accord de l'utilisateur.
    .DESCRIPTION
    Si Windows refuse le déclencheur d'ouverture de session à un compte standard, un raccourci dans le dossier Démarrage le remplace.
    #>
    param([string]$Time, [switch]$AtLogOn)
    $definition = if ($Time -or $AtLogOn) { New-RBScheduleDefinition -Time $Time -AtLogOn:$AtLogOn } else { $null }
    $dailyDefinition = if ($Time -and $AtLogOn) { New-RBScheduleDefinition -Time $Time } else { $null }
    $shortcutPath = Get-RBStartupShortcut
    $existingTask = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction Ignore
    $previousTaskXml = if ($existingTask) { Export-ScheduledTask -TaskName $script:TaskName -ErrorAction Stop } else { $null }
    $previousShortcut = $null
    if (Test-Path -LiteralPath $shortcutPath) {
        $old = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcutPath)
        $previousShortcut = @{ TargetPath = $old.TargetPath; Arguments = $old.Arguments; WindowStyle = $old.WindowStyle }
    }
    if (-not $Time -and -not $AtLogOn) { Remove-RBSchedule; return }
    try {
        Remove-RBSchedule
        try { $null = Register-ScheduledTask -TaskName $script:TaskName @definition -Force -ErrorAction Stop }
        catch {
            if (-not $AtLogOn) { throw }
            if ($dailyDefinition) {
                $null = Register-ScheduledTask -TaskName $script:TaskName @dailyDefinition -Force -ErrorAction Stop
            }
            $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcutPath)
            $shortcut.TargetPath = $definition.Action.Execute
            $shortcut.Arguments = $definition.Action.Arguments
            $shortcut.WindowStyle = 7
            $shortcut.Save()
        }
    }
    catch {
        $failure = $_
        try {
            Remove-RBSchedule
            if ($previousTaskXml) { $null = Register-ScheduledTask -TaskName $script:TaskName -Xml $previousTaskXml -Force -ErrorAction Stop }
            if ($previousShortcut) {
                $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcutPath)
                $shortcut.TargetPath = $previousShortcut.TargetPath
                $shortcut.Arguments = $previousShortcut.Arguments
                $shortcut.WindowStyle = $previousShortcut.WindowStyle
                $shortcut.Save()
            }
        }
        catch { Write-Verbose "Impossible de rétablir l'ancienne planification : $_" }
        throw $failure
    }
}

function Remove-RBSchedule {
    if (Get-ScheduledTask -TaskName $script:TaskName -ErrorAction Ignore) { Unregister-ScheduledTask -TaskName $script:TaskName -Confirm:$false -ErrorAction Stop }
    if (Test-Path -LiteralPath (Get-RBStartupShortcut)) { Remove-Item -LiteralPath (Get-RBStartupShortcut) }
}

function Get-RBScheduleScriptPath {
    param([string]$Arguments)
    if ($Arguments -and $Arguments -match '-File\s+"([^"]+)"') { return $Matches[1] }
    if ($Arguments -and $Arguments -match '-File\s+(\S+)') { return $Matches[1] }
    $null
}

function Get-RBSchedule {
    $task = Get-ScheduledTask -TaskName $script:TaskName -ErrorAction Ignore
    $shortcutPath = Get-RBStartupShortcut
    $hasShortcut = Test-Path -LiteralPath $shortcutPath
    $schedule = [pscustomobject]@{ Active = $false; Time = $null; AtLogOn = $hasShortcut; NextRun = $null; ScriptPath = $null; WrongPath = $false }
    if ($task) {
        foreach ($trigger in $task.Triggers) {
            if ($trigger.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger') { $schedule.AtLogOn = $true }
            elseif ($trigger.StartBoundary) { $schedule.Time = ([datetime]$trigger.StartBoundary).ToString('HH:mm') }
        }
        $schedule.NextRun = ($task | Get-ScheduledTaskInfo -ErrorAction Ignore)?.NextRunTime
        foreach ($action in $task.Actions) {
            $path = Get-RBScheduleScriptPath $action.Arguments
            if ($path) { $schedule.ScriptPath = $path; break }
        }
    }
    if (-not $schedule.ScriptPath -and $hasShortcut) {
        try {
            $shortcut = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcutPath)
            $schedule.ScriptPath = Get-RBScheduleScriptPath $shortcut.Arguments
        }
        catch { Write-Verbose "$_" }
    }
    $expected = [IO.Path]::GetFullPath((Join-Path $script:RepoRoot 'relicbox.ps1'))
    if ($schedule.ScriptPath) {
        try { $actual = [IO.Path]::GetFullPath($schedule.ScriptPath) } catch { $actual = $schedule.ScriptPath }
        $schedule.WrongPath = -not $actual.Equals($expected, [StringComparison]::OrdinalIgnoreCase)
    }
    $schedule.Active = [bool]($schedule.Time -or $schedule.AtLogOn)
    $schedule
}
