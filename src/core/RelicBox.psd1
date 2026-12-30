@{
    RootModule        = 'RelicBox.psm1'
    ModuleVersion     = '0.3.0'
    GUID              = 'c1f3f5de-52a1-4f0c-9a0b-6f7f4d6f2b11'
    Author            = 'znvcx'
    Description       = 'Coeur de RelicBox : modules, inventaire, comparaison.'
    PowerShellVersion = '7.5'
    FunctionsToExport = @(
        'Get-RBText', 'Get-RBLocalized', 'Convert-RBAccountPath', 'ConvertTo-RBArchiveName',
        'ConvertTo-RBPortablePath', 'Resolve-RBPortablePath', 'Measure-RBDirectory', 'Get-RBRegistryPath',
        'Protect-RBText', 'Test-RBSecretName', 'Test-RBSecretText', 'Test-RBSecretFolder',
        'Set-RBLogPath', 'Write-RBLog',
        'Get-RBConfig', 'Save-RBConfig', 'Test-RBSelected', 'New-RBRecoveryKey', 'Get-RBRecipient',
        'New-RBItem', 'New-RBClaim', 'New-RBCollected', 'New-RBPathEntry', 'New-RBRegistryEntry',
        'New-RBDataEntry', 'Get-RBRegistryValues', 'New-RBOperation', 'New-RBFileOperation',
        'Get-RBStandardOperations', 'ConvertTo-RBVerification',
        'Get-RBModule', 'New-RBContext', 'Invoke-RBDetect', 'Invoke-RBModuleFunction',
        'New-RBModuleFromTemplate', 'Get-RBModulePreview', 'Install-RBModule', 'Uninstall-RBModule',
        'Get-RBCatalog', 'Save-RBCatalogModule', 'Copy-RBPortable',
        'Get-RBProfileId', 'New-RBInventory', 'Export-RBInventory', 'Import-RBInventory',
        'Compare-RBInventory', 'Get-RBTriage', 'Resolve-RBSelection',
        'Write-RBArchive', 'Open-RBArchive', 'Get-RBPlace', 'Find-RBBackupFolder',
        'Resolve-RBLocation', 'Get-RBRcloneEnvironment', 'Connect-RBDrive',
        'New-RBRepository', 'Connect-RBRepository', 'Get-RBSnapshot', 'Open-RBSnapshot',
        'New-RBBackup', 'New-RBRestoreContext', 'New-RBRestorePlan', 'New-RBUndoArchive',
        'New-RBRestorePoint', 'Invoke-RBRestore', 'Test-RBRestore',
        'Get-RBState', 'Invoke-RBLocked', 'Invoke-RBRepositoryBackup', 'Invoke-RBAutomatic',
        'Get-RBSchedule', 'Set-RBSchedule',
        'Get-RBTelemetry', 'Set-RBTelemetry', 'Send-RBTelemetry',
        'ConvertTo-RBModuleId', 'Format-RBSize', 'Invoke-RBAnalysis', 'Invoke-RBArchiveBackup',
        'Get-RBRestoreItem', 'Format-RBRestorePlan', 'Save-RBRestoreReport'
    )
    CmdletsToExport   = @()
    AliasesToExport   = @()
}
