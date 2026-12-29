function Detect {
    param($Context)
    $editors = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'editors.json') -Raw | ConvertFrom-Json -AsHashtable
    $parts = [ordered]@{
        'settings.json'    = Get-RBLocalized @{ fr = 'paramètres'; en = 'settings' }
        'keybindings.json' = Get-RBLocalized @{ fr = 'raccourcis clavier'; en = 'key bindings' }
        'tasks.json'       = Get-RBLocalized @{ fr = 'tâches'; en = 'tasks' }
        'mcp.json'         = Get-RBLocalized @{ fr = 'serveurs MCP'; en = 'MCP servers' }
        'snippets'         = Get-RBLocalized @{ fr = 'extraits'; en = 'snippets' }
        'profiles'         = Get-RBLocalized @{ fr = 'profils'; en = 'profiles' }
    }
    foreach ($editor in $editors) {
        $data = Join-Path $Context.Roots.RoamingAppData $editor.data
        $home_ = Join-Path $Context.Roots.UserProfile $editor.home
        foreach ($folder in $data, $home_) { if (Test-Path -LiteralPath $folder) { New-RBClaim -Path $folder } }

        foreach ($part in $parts.Keys) {
            $path = Join-Path $data "User\$part"
            if (-not (Test-Path -LiteralPath $path)) { continue }
            if ((Test-Path -LiteralPath $path -PathType Container) -and -not (Get-ChildItem -LiteralPath $path)) { continue }
            # mcp.json contient souvent des clés d'API.
            New-RBItem -Key "$($editor.id)/$part" -Name "$($editor.name) : $($parts[$part])" -Path $path -Sensitive:($part -eq 'mcp.json')
        }

        $list = Join-Path $home_ 'extensions\extensions.json'
        if (Test-Path -LiteralPath $list) {
            $extensions = @(Get-Content -LiteralPath $list -Raw | ConvertFrom-Json -AsHashtable | Where-Object { $_ } | ForEach-Object {
                    [ordered]@{ id = $_.identifier.id; version = "$($_['version'])" } } | Sort-Object { $_.id })
            if ($extensions) {
                New-RBItem -Key "$($editor.id)/extensions" -Name "$($editor.name) : extensions ($($extensions.Count))" -Details ([ordered]@{ extensions = $extensions })
            }
        }
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) {
        $entry = if ($item.Path) { New-RBPathEntry $Context $item.Path } else { New-RBDataEntry $item.Details }
        New-RBCollected $item.Key @($entry)
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    if ($Phase -eq 'Apply') {
        $command = Get-Command $Operation.Data.command -CommandType Application -ErrorAction Ignore | Select-Object -First 1
        if (-not $command) {
            throw ((Get-RBLocalized @{ fr = "Commande « {0} » introuvable : installez d'abord l'éditeur."; en = 'Command "{0}" not found: install the editor first.' }) -f $Operation.Data.command)
        }
        $null = & $command.Source --install-extension $Operation.Data.extension
        if ($LASTEXITCODE -ne 0) { throw "$($Operation.Data.command) : code $LASTEXITCODE" }
        return
    }
    $editors = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'editors.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($item in $Items) {
        Get-RBStandardOperations $Context $item
        foreach ($entry in $item.entries | Where-Object type -EQ 'data') {
            $id = ($item.id -replace '^vscode:') -replace '/.*$'
            $editor = $editors | Where-Object id -EQ $id
            $list = Join-Path $Context.Roots.UserProfile "$($editor.home)\extensions\extensions.json"
            $installed = if (Test-Path -LiteralPath $list) { Get-Content -LiteralPath $list -Raw | ConvertFrom-Json -AsHashtable | ForEach-Object { $_.identifier.id } }
            foreach ($extension in $entry.value.extensions) {
                if ($extension.id -notmatch '^[\w-]+\.[\w.-]+$') { continue }
                New-RBOperation module.action $item "$($editor.name) : $($extension.id)" -Data @{ command = $editor.command; extension = $extension.id } `
                    -State $(if ($extension.id -in $installed) { 'same' } else { 'create' })
            }
        }
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
