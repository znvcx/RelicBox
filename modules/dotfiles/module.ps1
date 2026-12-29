function Detect {
    param($Context)
    $userProfile = $Context.Roots.UserProfile
    $catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'files.json') -Raw | ConvertFrom-Json -AsHashtable

    foreach ($file in $catalog.files) {
        $path = Join-Path $userProfile $file.path
        if (Test-Path -LiteralPath $path) {
            New-RBItem -Key $file.path -Name $file.path -Path $path -Sensitive:([bool]$file['sensitive'])
        }
    }

    # .ssh : tout fichier qui n'est pas connu comme public est traité comme une clé privée.
    $ssh = Join-Path $userProfile '.ssh'
    if (Test-Path -LiteralPath $ssh) {
        New-RBClaim -Path $ssh
        foreach ($file in Get-ChildItem -LiteralPath $ssh -File -Force) {
            if ($file.Name -like '*.old') { continue }
            $public = $file.Name -in 'config', 'known_hosts', 'authorized_keys' -or $file.Extension -eq '.pub'
            New-RBItem -Key ".ssh/$($file.Name)" -Name ".ssh/$($file.Name)" -Path $file.FullName -Sensitive:(-not $public)
        }
    }

    foreach ($name in $catalog.ignored) {
        $path = Join-Path $userProfile $name
        if (Test-Path -LiteralPath $path) { New-RBClaim -Path $path }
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
