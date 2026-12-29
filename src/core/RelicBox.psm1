Set-StrictMode -Version 3.0

$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot)
$script:CoreVersion = '0.1.0'

foreach ($file in 'Text', 'Paths', 'Security', 'Items', 'Modules', 'Inventory') {
    . (Join-Path $PSScriptRoot "$file.ps1")
}
Set-RBLanguage 'fr'

Export-ModuleMember -Function '*-RB*'
