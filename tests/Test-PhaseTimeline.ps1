$ErrorActionPreference = 'Stop'
$types = @(Add-Type -Path (Join-Path $PSScriptRoot '../launcher/PhaseTimeline.cs') -PassThru)
$type = $types | Where-Object FullName -eq 'LabStudio.PhaseTimeline'
$build = $type.GetMethod('Build', [System.Reflection.BindingFlags]'Static, NonPublic')
$count = $type.GetMethod('CompletedCount', [System.Reflection.BindingFlags]'Static, NonPublic')
$labels = [string[]]@('First', 'Second', 'Third', 'Fourth')

function Get-Phases($scenario, $status, $percent, $step) {
    $args = [object[]]::new(5)
    $args[0] = $labels; $args[1] = $scenario; $args[2] = $status
    $args[3] = [int]$percent; $args[4] = if ($null -eq $step) { $null } else { [int]$step }
    return $build.Invoke($null, $args)
}

$unknown = @(Get-Phases 'client' 'starting' -1 $null)
if (($unknown.Kind -join ',') -ne 'pending,pending,pending,pending' -or
    @($unknown | Where-Object Detail -ne 'Awaiting progress').Count) { throw 'Unknown progress must not invent an active phase.' }
$running = @(Get-Phases 'client' 'running' 25 1)
if (($running.Kind -join ',') -ne 'done,active,pending,pending' -or $running[1].Detail -ne 'In progress') {
    throw 'Reported completed phases were not represented correctly.'
}
$waiting = @(Get-Phases 'client' 'waiting' 25 1)
if ($waiting[1].Detail -ne 'Waiting for confirmation') { throw 'Prompt state was not shown on the active phase.' }
$failed = @(Get-Phases 'client' 'failed' 25 1)
if ($failed[1].Kind -ne 'failed' -or $failed[0].Detail -ne 'Completed') { throw 'Failure state lost phase progress.' }
$cancelled = @(Get-Phases 'client' 'cancelled' 25 1)
if ($cancelled[1].Detail -ne 'Cancelled') { throw 'Cancellation state was not shown.' }
$finalizing = @(Get-Phases 'client' 'running' 100 4)
if ($finalizing[3].Detail -ne 'Finishing up') { throw 'Completion was claimed before runner success.' }
$finalFailure = @(Get-Phases 'client' 'failed' 100 4)
if ($finalFailure[3].Detail -ne 'Completion not confirmed') { throw 'Finalization failure was not represented honestly.' }
$complete = @(Get-Phases 'client' 'completed' 100 -1)
if (@($complete | Where-Object Kind -ne 'done').Count) { throw 'Successful completion must show every phase completed.' }
$legacy = @(Get-Phases 'client' 'running' 25 $null)
$arc = @(Get-Phases 'arc' 'running' 25 $null)
if ($legacy[1].Kind -ne 'active' -or @($arc | Where-Object Kind -ne 'pending').Count) {
    throw 'Legacy progress inference must not infer Arc stages.'
}
Write-Host 'PASS: phase tiles reflect unknown, active, terminal, finalizing and legacy progress'
