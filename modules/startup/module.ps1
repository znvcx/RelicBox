function Get-Program([string]$Command) {
    # Les arguments peuvent contenir un secret : on ne garde que le programme.
    if ($Command -match '^\s*"([^"]+)"') { $Matches[1] }
    elseif ($Command -match '(?i)^\s*(.+?\.(exe|cmd|bat|ps1|vbs))(\s|$)') { $Matches[1] }
    else { ($Command.Trim() -split '\s+')[0] }
}

function Detect {
    param($Context)
    $values = Get-RBRegistryValues (Join-Path $Context.Hkcu 'Software\Microsoft\Windows\CurrentVersion\Run')
    foreach ($name in $values.Keys) {
        if (-not $name) { continue }
        New-RBItem -Key "run/$name" -Name $name -Sensitive:(Test-RBSecretText $values[$name]) -Details ([ordered]@{ program = Get-Program $values[$name] })
    }
    $folder = Join-Path $Context.Roots.StartMenu 'Programs\Startup'
    if (Test-Path -LiteralPath $folder) {
        foreach ($file in Get-ChildItem -LiteralPath $folder -File | Where-Object Name -NE 'desktop.ini') {
            New-RBItem -Key "folder/$($file.Name)" -Name $file.BaseName -Path $file.FullName
        }
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) {
        $entries = if ($item.Path) { New-RBPathEntry $Context $item.Path }
        else { New-RBRegistryEntry $Context 'Software\Microsoft\Windows\CurrentVersion\Run' -Name ([WildcardPattern]::Escape($item.Name)) }
        New-RBCollected $item.Key @($entries)
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    foreach ($item in $Items) { Get-RBStandardOperations $Context $item }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
