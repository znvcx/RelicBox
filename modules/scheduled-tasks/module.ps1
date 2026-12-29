function Detect {
    param($Context)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
    foreach ($task in Get-ScheduledTask | Sort-Object TaskPath, TaskName) {
        if ($task.TaskPath -like '\Microsoft\*' -or $task.TaskPath -like '\SoftLanding\*') { continue }
        # Les tâches d'éditeurs sont recréées par leur logiciel : seules celles de l'utilisateur sont cochées.
        # Un nom qui contient un SID appartient à un programme de mise à jour.
        $mine = $task.Author -eq $me -and "$($task.TaskPath)$($task.TaskName)" -notmatch 'S-1-5-21-|^\\GoogleUserPEH\\'
        # Les arguments peuvent contenir un mot de passe : seul le programme est noté.
        $programs = @($task.Actions | ForEach-Object { if ($_.PSObject.Properties['Execute']) { $_.Execute } })
        New-RBItem -Key "$($task.TaskPath)$($task.TaskName)" -Name $task.TaskName -DefaultSelected $mine -NeedsAdmin:("$($task.Principal.RunLevel)" -eq 'Highest') `
            -Details ([ordered]@{ author = "$($task.Author)"; programs = $programs })
    }
}

function Collect {
    param($Context, $Items)
    $me = [Security.Principal.WindowsIdentity]::GetCurrent()
    foreach ($item in $Items) {
        $split = $item.Key.LastIndexOf('\') + 1
        $path = $item.Key.Substring(0, $split)
        $name = $item.Key.Substring($split)
        New-RBCollected $item.Key @(New-RBDataEntry ([ordered]@{
                    path = $path; name = $name; sid = $me.User.Value; account = $me.Name; needsAdmin = $item.NeedsAdmin
                    xml = "$(Export-ScheduledTask -TaskPath $path -TaskName $name)" }))
    }
}

function Restore {
    param($Context, $Phase, $Items, $Operation)
    if ($Phase -eq 'Apply') {
        $null = Register-ScheduledTask -TaskPath $Operation.Data.path -TaskName $Operation.Data.name -Xml $Operation.Data.xml
        return
    }
    $me = [Security.Principal.WindowsIdentity]::GetCurrent()
    foreach ($item in $Items) {
        $task = $item.entries[0].value
        # La tâche doit tourner sous le nouveau compte et viser ses dossiers.
        $xml = (Convert-RBAccountPath $task.xml $Context).Replace($task.sid, $me.User.Value).Replace(
            [Security.SecurityElement]::Escape($task.account), [Security.SecurityElement]::Escape($me.Name))
        $exists = Get-ScheduledTask -TaskPath $task.path -TaskName $task.name -ErrorAction Ignore
        New-RBOperation module.action $item ((Get-RBLocalized @{ fr = 'Créer la tâche planifiée {0}{1}'; en = 'Create scheduled task {0}{1}' }) -f $task.path, $task.name) `
            -NeedsAdmin:$task.needsAdmin -Data @{ path = $task.path; name = $task.name; xml = $xml } -State $(if ($exists) { 'same' } else { 'create' })
    }
}

function Verify {
    param($Context, $Items)
    Restore -Context $Context -Phase Plan -Items $Items | ConvertTo-RBVerification
}
