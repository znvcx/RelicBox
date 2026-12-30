Set-StrictMode -Version 3.0

$script:RepoRoot = Split-Path (Split-Path $PSScriptRoot)

foreach ($file in 'Constants', 'Text', 'Paths', 'Security', 'Log', 'Config', 'Items', 'Entries', 'Modules', 'Inventory', 'Triage', 'Tools', 'Archive', 'Repository', 'Backup', 'Restore', 'Schedule', 'Telemetry', 'ModuleStore', 'Workflows') {
    . (Join-Path $PSScriptRoot "$file.ps1")
}
Set-RBLanguage 'fr'
Update-RBPath

$publicFunctions = @(
    # Textes et chemins
    'Get-RBText', 'Get-RBLocalized', 'Convert-RBAccountPath', 'ConvertTo-RBArchiveName',
    'ConvertTo-RBPortablePath', 'Resolve-RBPortablePath', 'Measure-RBDirectory', 'Get-RBRegistryPath'
    # Sécurité et journal
    'Protect-RBText', 'Test-RBSecretName', 'Test-RBSecretText', 'Test-RBSecretFolder',
    'Set-RBLogPath', 'Write-RBLog'
    # Configuration et clés
    'Get-RBConfig', 'Save-RBConfig', 'Test-RBSelected', 'New-RBRecoveryKey', 'Get-RBRecipient'
    # Éléments et entrées
    'New-RBItem', 'New-RBClaim', 'New-RBCollected', 'New-RBPathEntry', 'New-RBRegistryEntry',
    'New-RBDataEntry', 'Get-RBRegistryValues', 'New-RBOperation', 'New-RBFileOperation',
    'Get-RBStandardOperations', 'ConvertTo-RBVerification'
    # Modules et catalogue
    'Get-RBModule', 'New-RBContext', 'Invoke-RBDetect', 'Invoke-RBModuleFunction',
    'New-RBModuleFromTemplate', 'Get-RBModulePreview', 'Install-RBModule', 'Uninstall-RBModule',
    'Get-RBCatalog', 'Save-RBCatalogModule', 'Copy-RBPortable'
    # Inventaire et triage
    'Get-RBProfileId', 'New-RBInventory', 'Export-RBInventory', 'Import-RBInventory',
    'Compare-RBInventory', 'Get-RBTriage', 'Resolve-RBSelection'
    # Archive et dépôt
    'Write-RBArchive', 'Open-RBArchive', 'Get-RBPlace', 'Find-RBBackupFolder',
    'Resolve-RBLocation', 'Get-RBRcloneEnvironment', 'Connect-RBDrive',
    'New-RBRepository', 'Connect-RBRepository', 'Get-RBSnapshot', 'Open-RBSnapshot'
    # Sauvegarde, restauration et planification
    'New-RBBackup', 'New-RBRestoreContext', 'New-RBRestorePlan', 'New-RBUndoArchive',
    'New-RBRestorePoint', 'Invoke-RBRestore', 'Test-RBRestore',
    'Get-RBState', 'Invoke-RBLocked', 'Invoke-RBRepositoryBackup', 'Invoke-RBAutomatic',
    'Get-RBSchedule', 'Set-RBSchedule'
    # Participation : être compté, sur accord
    'Get-RBTelemetry', 'Set-RBTelemetry', 'Send-RBTelemetry'
    # Orchestration partagée CLI/UI
    'ConvertTo-RBModuleId', 'Format-RBSize', 'Invoke-RBAnalysis', 'Invoke-RBArchiveBackup',
    'Get-RBRestoreItem', 'Format-RBRestorePlan', 'Save-RBRestoreReport'
)

Export-ModuleMember -Function $publicFunctions
