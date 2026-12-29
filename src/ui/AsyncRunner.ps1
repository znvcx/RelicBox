# Gestionnaire de tâches asynchrones typé : un seul runspace et un état synchronisé (sans $global: ni concaténation de code).

function Initialize-RBAsyncRunner {
    param(
        [Parameter(Mandatory)][string]$CoreManifest,
        [Parameter(Mandatory)][string]$DataPath,
        [string]$TestSetup
    )
    $shared = [hashtable]::Synchronized(@{
            Progress   = ''
            Identity   = $null
            Opened     = $null
            Repository = $null
            Plan       = @()
            Context    = $null
            Include    = @()
        })
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('shared', $shared)
    $runspace.SessionStateProxy.SetVariable('dataPath', $DataPath)
    $setup = [powershell]::Create()
    $setup.Runspace = $runspace
    $initScript = {
        param($Core, $TestSetup)
        $ErrorActionPreference = 'Stop'
        try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { }
        Import-Module $Core -Global
        Set-RBLogPath (Join-Path $dataPath 'logs')
        $global:progress = { param($Text) $shared.Progress = "$Text" }
        $global:options = @{}
        $global:restorePoint = { New-RBRestorePoint }
        $global:findPlaces = { Get-RBPlace }
        if ($TestSetup) { . $TestSetup }
    }
    $null = $setup.AddScript($initScript).AddArgument($CoreManifest).AddArgument($TestSetup)
    try { $null = $setup.Invoke() } finally { $setup.Dispose() }
    [pscustomobject]@{
        Shared   = $shared
        Runspace = $runspace
    }
}

function Set-Busy([bool]$Busy, [string]$Text) {
    $app.Busy = $Busy
    $ui.BusyCard.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    $ui.Pages.IsEnabled = $ui.Nav.IsEnabled = -not $Busy
    $ui.Pages.Opacity = if ($Busy) { 0.4 } else { 1 }
    if ($Busy) { $ui.BusyTitle.Text = $Text; $ui.BusyText.Text = ''; $ui.Status.Text = '' }
}

function Start-Work {
    <# Exécute Script hors du fil de l'interface, puis Done(résultats) dans celui-ci. En cas d'erreur, affiche un message. #>
    param([string]$Text, [scriptblock]$Script, [object[]]$Arguments = @(), [scriptblock]$Done)
    if ($app.Busy) { return }
    $shared.Progress = $Text
    Set-Busy $true $Text
    $shell = [powershell]::Create()
    $shell.Runspace = $runspace
    $null = $shell.AddScript($Script.ToString())
    foreach ($a in $Arguments) { $null = $shell.AddArgument($a) }
    $app.Task = @{ Shell = $shell; Handle = $shell.BeginInvoke(); Done = $Done }
}

function Start-RBDispatchTimer {
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [timespan]::FromMilliseconds(100)
    $timer.Add_Tick({
            $task = $app.Task
            if (-not $task) { return }
            if (-not $task.Handle.IsCompleted) {
                if ($shared.Progress -ne $ui.BusyTitle.Text) { $ui.BusyText.Text = $shared.Progress }
                return
            }
            $app.Task = $null
            $output = @(); $problem = $null
            try { $output = @($task.Shell.EndInvoke($task.Handle)) }
            catch {
                $e = $_.Exception
                while ($e.InnerException) { $e = $e.InnerException }
                $problem = Protect-RBText $e.Message
            }
            finally { $task.Shell.Dispose() }
            Set-Busy $false
            if ($problem) {
                Write-RBLog 'interface.error' @{ message = $problem }
                $ui.Status.Text = Get-RBText 'ui.failed'
                & $app.Notify $problem
            }
            elseif ($task.Done) {
                try { & $task.Done $output }
                catch { & $app.Notify (Protect-RBText $_.Exception.Message) }
            }
            Update-Step
        })
    $timer.Start()
    $timer
}
