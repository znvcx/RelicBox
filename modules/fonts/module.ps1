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
