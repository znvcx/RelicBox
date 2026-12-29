function Detect {
    param($Context)
    $catalog = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'apps.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($app in $catalog.apps) {
        $path = Join-Path $Context.Roots[$app.root] $app.path.Replace('/', '\')
        if (Test-Path -LiteralPath $path) {
            New-RBItem -Key "$($app.root)/$($app.path)" -Name $app.name -Path $path -Sensitive:([bool]$app['sensitive'])
        }
    }
    foreach ($group in $catalog.ignored) {
        foreach ($name in $group.names) {
            # Un nom peut contenir « * ».
            foreach ($folder in Get-ChildItem -Path $Context.Roots[$group.root] -Filter $name -Directory -Force) { New-RBClaim -Path $folder.FullName }
        }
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
