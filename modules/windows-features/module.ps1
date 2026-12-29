function Detect {
    param($Context)
    # Get-WindowsOptionalFeature exige les droits administrateur, cette classe CIM non.
    foreach ($feature in Get-CimInstance Win32_OptionalFeature -Filter 'InstallState=1' | Sort-Object Name) {
        New-RBItem -Key $feature.Name -Name ($feature.Caption ? $feature.Caption : $feature.Name) -NeedsAdmin -Details ([ordered]@{ feature = $feature.Name })
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) { New-RBCollected $item.Key @(New-RBDataEntry $item.Details) }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    if ($Phase -eq 'Apply') {
        $null = Enable-WindowsOptionalFeature -Online -FeatureName $Operation.Data.feature -All -NoRestart
        return
    }
    $enabled = @(Get-CimInstance Win32_OptionalFeature -Filter 'InstallState=1' | ForEach-Object Name)
    foreach ($item in $Items) {
        $feature = $item.entries[0].value.feature
        New-RBOperation module.action $item ((Get-RBLocalized @{ fr = 'Activer {0}'; en = 'Enable {0}' }) -f $item.name) -NeedsAdmin `
            -Data @{ feature = $feature } -State $(if ($feature -in $enabled) { 'same' } else { 'create' })
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
