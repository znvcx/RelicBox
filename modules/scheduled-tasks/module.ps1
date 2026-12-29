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
