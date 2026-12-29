function Detect {
    param($Context)
    $local = $Context.Roots.LocalAppData
    $candidates = [ordered]@{
        'windows-terminal'          = 'Windows Terminal', (Join-Path $local 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json')
        'windows-terminal-preview'  = 'Windows Terminal Preview', (Join-Path $local 'Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json')
        'windows-terminal-unpackaged' = 'Windows Terminal', (Join-Path $local 'Microsoft\Windows Terminal\settings.json')
    }
    foreach ($folder in 'PowerShell', 'WindowsPowerShell') {
        foreach ($file in 'profile.ps1', 'Microsoft.PowerShell_profile.ps1', 'Microsoft.VSCode_profile.ps1', 'powershell.config.json') {
            $candidates["$folder/$file"] = "$folder : $file", (Join-Path $Context.Roots.Documents "$folder\$file")
        }
    }
    foreach ($key in $candidates.Keys) {
        $name, $path = $candidates[$key]
        if (Test-Path -LiteralPath $path) { New-RBItem -Key $key -Name $name -Path $path }
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) { New-RBCollected $item.Key @(New-RBPathEntry $Context $item.Path) }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    foreach ($item in $Items) { Get-RBStandardOperations $Context $item }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
