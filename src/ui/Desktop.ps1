# Utilitaires bureau Windows (notifications, presse-papiers privé) hors de src/core/.

function Show-RBNotification {
    param([Parameter(Mandatory)][string]$Text, [switch]$Failure)
    Add-Type -AssemblyName System.Windows.Forms, System.Drawing
    $icon = [Windows.Forms.NotifyIcon]::new()
    try {
        $icon.Icon = [Drawing.SystemIcons]::($(if ($Failure) { 'Warning' } else { 'Information' }))
        $icon.Text = 'RelicBox'
        $icon.Visible = $true
        $icon.ShowBalloonTip(5000, 'RelicBox', $Text, $(if ($Failure) { 'Warning' } else { 'Info' }))
        $end = [DateTime]::Now.AddSeconds(6)
        while ([DateTime]::Now -lt $end) { [Windows.Forms.Application]::DoEvents(); Start-Sleep -Milliseconds 100 }
    }
    finally { $icon.Dispose() }
}

function Set-RBPrivateClipboard {
    <# Copie un secret en demandant à Windows de l'exclure de l'historique et du presse-papiers cloud. #>
    param([Parameter(Mandatory)][string]$Text)
    Add-Type -AssemblyName System.Windows.Forms
    $data = [Windows.Forms.DataObject]::new()
    $data.SetText($Text)
    foreach ($format in 'ExcludeClipboardContentFromMonitorProcessing', 'CanIncludeInClipboardHistory', 'CanUploadToCloudClipboard') {
        $data.SetData($format, [IO.MemoryStream]::new([byte[]](0, 0, 0, 0)))
    }
    [Windows.Forms.Clipboard]::SetDataObject($data, $true)
}

function Clear-RBClipboard {
    param([string]$Secret)
    try {
        Add-Type -AssemblyName System.Windows.Forms
        # Un morceau de la clé (un double-clic s'arrête aux tirets) doit aussi être effacé.
        $holdsSecret = {
            if (-not [Windows.Forms.Clipboard]::ContainsText()) { return $false }
            $text = [Windows.Forms.Clipboard]::GetText()
            $part = $text.Trim()
            $text.Contains($Secret) -or ($part.Length -ge 8 -and $Secret.Contains($part))
        }
        if ($Secret -and -not (& $holdsSecret)) { return $true }
        [Windows.Forms.Clipboard]::Clear()
        return (-not $Secret -or -not (& $holdsSecret))
    }
    catch {
        Write-Verbose "$_"
        return $false
    }
}
