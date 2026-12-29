function Detect {
    param($Context)
    $values = Get-RBRegistryValues (Join-Path $Context.Hkcu 'Software\Microsoft\Windows NT\CurrentVersion\Fonts')
    foreach ($name in $values.Keys) {
        # Une police utilisateur est déclarée avec son chemin complet.
        $path = [Environment]::ExpandEnvironmentVariables("$($values[$name])")
        if (-not $path -or -not [IO.Path]::IsPathRooted($path) -or -not (Test-Path -LiteralPath $path)) { continue }
        # Une police rangée ailleurs (Adobe Fonts, par exemple) est gérée par son logiciel.
        if (-not $path.StartsWith("$($Context.Roots.Fonts)\", [StringComparison]::OrdinalIgnoreCase)) { continue }
        New-RBItem -Key $name -Name $name -Path $path
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) {
        New-RBCollected $item.Key @(
            New-RBPathEntry $Context $item.Path
            New-RBRegistryEntry $Context 'Software\Microsoft\Windows NT\CurrentVersion\Fonts' -Name ([WildcardPattern]::Escape($item.Key))
        )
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
