function Detect {
    param($Context)
    $desktop = $Context.Roots.Desktop
    if (Test-Path -LiteralPath $desktop) {
        foreach ($file in Get-ChildItem -LiteralPath $desktop -File | Where-Object Extension -In '.lnk', '.url') {
            New-RBItem -Key "desktop/$($file.Name)" -Name $file.BaseName -Path $file.FullName -Description (Get-RBLocalized @{ fr = 'Bureau'; en = 'Desktop' })
        }
    }
    $programs = Join-Path $Context.Roots.StartMenu 'Programs'
    if (Test-Path -LiteralPath $programs) {
        New-RBItem -Key 'start-menu' -Name (Get-RBLocalized @{ fr = 'Raccourcis du menu Démarrer'; en = 'Start menu shortcuts' }) -Path $programs
    }
    $taskbar = Join-Path $Context.Roots.RoamingAppData 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
    if (Test-Path -LiteralPath $taskbar) {
        $pins = @(Get-ChildItem -LiteralPath $taskbar -Filter '*.lnk' | Sort-Object Name | ForEach-Object BaseName)
        New-RBItem -Key 'taskbar-pins' -Name (Get-RBLocalized @{ fr = 'Épinglés de la barre des tâches'; en = 'Taskbar pins' }) -Path $taskbar -Details ([ordered]@{ pins = $pins })
    }
    $start = Join-Path $Context.Roots.LocalAppData 'Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState\start2.bin'
    if (Test-Path -LiteralPath $start) {
        New-RBItem -Key 'start-pins' -Name (Get-RBLocalized @{ fr = 'Épinglés du menu Démarrer'; en = 'Start menu pins' }) -Path $start
    }
}

function Collect {
    param($Context, $Items)
    foreach ($item in $Items) {
        # Windows ne permet pas de réappliquer ces épinglés : la liste suffit.
        $entry = if ($item.Key -eq 'taskbar-pins') { New-RBDataEntry $item.Details } else { New-RBPathEntry $Context $item.Path }
        New-RBCollected $item.Key @($entry)
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    foreach ($item in $Items) {
        Get-RBStandardOperations $Context $item
        foreach ($entry in $item.entries | Where-Object type -EQ 'data') {
            New-RBOperation manual $item ((Get-RBLocalized @{ fr = 'Épingler à la barre des tâches : {0}'; en = 'Pin to the taskbar: {0}' }) -f ($entry.value.pins -join ', '))
        }
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
