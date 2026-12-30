# Contrôleur des réglages, des modules et du journal.

function Copy-App {
    $destination = (Get-RBConfig $DataPath).destination
    $folder = if ($destination -and $destination -notlike 'rclone:*') { Split-Path $destination } else { Select-Folder }
    if (-not $folder) { return }
    Start-Work (Get-RBText 'ui.dest.copying') { param($Folder) Copy-RBPortable $Folder } @($folder) { param($Output) & $app.Notify (Get-RBText 'ui.dest.copied' $Output[-1]) }
}

function Update-Modules {
    $ui.ModuleList.ItemsSource = @(Get-RBModule | ForEach-Object {
            $row = [RelicBox.Row]::new()
            $row.Id = $_.Id; $row.Name = if ($_.Manifest) { Get-RBLocalized $_.Manifest.name } else { $_.Id }
            $row.Badge = "$($_.Manifest?['version'])"; $row.Default = $_.IsBuiltIn
            $row.SizeText = Get-RBText $(if ($_.IsBuiltIn) { 'ui.modules.builtin' } else { 'ui.modules.added' })
            $row.Detail = if ($_.IsValid) { Get-RBLocalized $_.Manifest.description } else { $_.Errors -join ' ' }
            $row
        })
}

function Install-Reviewed([string]$Folder) {
    $preview = Get-RBModulePreview $Folder
    $answer = Show-Prompt (Get-RBText 'ui.modules.review' (Get-RBLocalized $preview.Manifest.name) $preview.Hash) -Code $preview.Code
    if (-not $answer.Ok) { return }
    $null = Install-RBModule $preview.Path $preview.Hash
    Update-Modules
    $ui.Status.Text = Get-RBText 'ui.modules.installed'
}

function Update-Log {
    $files = @(Get-ChildItem -LiteralPath (Join-Path $DataPath 'logs') -Filter '*.jsonl' | Sort-Object Name | Select-Object -Last 7)
    $tail = @()
    for ($i = $files.Count - 1; $i -ge 0 -and $tail.Count -lt 400; $i--) {
        $tail = @(Get-Content -LiteralPath $files[$i].FullName -Encoding utf8 -Tail (400 - $tail.Count)) + $tail
    }
    $lines = @($tail | ForEach-Object {
            try {
                $entry = $_ | ConvertFrom-Json -AsHashtable
                $rest = @($entry.Keys | Where-Object { $_ -notin 'time', 'event' -and "$($entry[$_])" } | ForEach-Object { "$_=$($entry[$_])" }) -join '  '
                "$(([datetime]$entry.time).ToLocalTime().ToString('dd.MM HH:mm:ss'))  $($entry.event)  $rest"
            }
            catch { }
        })
    [array]::Reverse($lines)
    $ui.LogText.Text = if ($lines) { $lines -join "`r`n" } else { Get-RBText 'ui.log.empty' }
}

function Send-Telemetry {
    <# Envoi ou retrait en arrière-plan, sans bloquer la fenêtre. Ne fait rien sans accord. #>
    $shell = [powershell]::Create()
    $null = $shell.AddScript({ param($Core, $Path) Import-Module $Core; Send-RBTelemetry $Path }).AddArgument($coreManifest).AddArgument($DataPath)
    $app.Telemetry = @{ Shell = $shell; Handle = $shell.BeginInvoke() }
}

function Set-Telemetry([bool]$Enabled) {
    Set-RBTelemetry $DataPath $Enabled
    Send-Telemetry
}

function Update-Telemetry {
    $t = Get-RBTelemetry $DataPath
    $ui.TelemetryCard.Visibility = if ($t.Available) { 'Visible' } else { 'Collapsed' }
    $ui.TelemetryText.Text = if (-not $t.Enabled) { Get-RBText 'ui.telemetry.off' } else {
        $last = if ($t.LastSentAt) { Get-RBText 'ui.telemetry.sent' ([datetime]$t.LastSentAt).ToLocalTime().ToString('d MMMM yyyy', [cultureinfo]'fr-FR') } else { Get-RBText 'ui.telemetry.notYet' }
        "$(Get-RBText 'ui.telemetry.on') $last"
    }
    $ui.TelemetryButton.Content = Get-RBText $(if ($t.Enabled) { 'ui.telemetry.leave' } else { 'ui.telemetry.start' })
}

function Show-TelemetryQuestion {
    <# Première ouverture : la question est seule à l'écran. #>
    $ui.AskFacts.Text = Get-RBText 'ui.telemetry.facts' (Get-RBTelemetry $DataPath).Version
    $ui.Side.Visibility = 'Collapsed'
    [Windows.Controls.Grid]::SetColumn($ui.Pages, 0); [Windows.Controls.Grid]::SetColumnSpan($ui.Pages, 2)
    foreach ($page in $ui.Pages.Children) { $page.Visibility = if ($page.Name -eq 'PageAsk') { 'Visible' } else { 'Collapsed' } }
    $null = $ui.AskTitle.Focus()
}

function Complete-TelemetryQuestion([bool]$Enabled) {
    # Réponse impossible à enregistrer : on continue, la question reviendra à la prochaine ouverture.
    try { Set-Telemetry $Enabled } catch { & $app.Notify (Protect-RBText $_.Exception.Message) }
    $ui.Side.Visibility = 'Visible'
    [Windows.Controls.Grid]::SetColumnSpan($ui.Pages, 1); [Windows.Controls.Grid]::SetColumn($ui.Pages, 1)
    Show-Page 'PageHome'
}
