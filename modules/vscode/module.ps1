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
