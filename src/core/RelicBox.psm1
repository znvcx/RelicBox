Set-StrictMode -Version 3.0

$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot)
$script:CoreVersion = '0.2.0'

foreach ($file in 'Text', 'Paths', 'Security', 'Log', 'Config', 'Items', 'Entries', 'Modules', 'Inventory', 'Triage', 'Tools', 'Archive', 'Repository', 'Backup', 'Restore', 'Schedule', 'ModuleStore') {
    . (Join-Path $PSScriptRoot "$file.ps1")
}
Set-RBLanguage 'fr'
Update-RBPath

Export-ModuleMember -Function '*-RB*'
