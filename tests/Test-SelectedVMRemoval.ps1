param([string]$Case, [string]$OutputPath)

$ErrorActionPreference = 'Stop'
if ($Case) {
    $global:disk = 'F:\VMS\Disks\LAB-DC01.vhdx'
    $global:otherDisk = 'F:\VMS\Disks\OTHER.vhdx'
    $global:childDisk = 'F:\VMS\Disks\CHILD.vhdx'
    $global:testCase = $Case
    $selected = [pscustomobject]@{
        Id = [guid]'11111111-1111-1111-1111-111111111111'; Name = 'LAB-DC01'; State = 'Running'
        Disks = @($global:disk); Checkpoints = @()
    }
    $other = [pscustomobject]@{
        Id = [guid]'22222222-2222-2222-2222-222222222222'; Name = 'OTHER'; State = 'Off'
        Disks = @($global:otherDisk); Checkpoints = @()
    }
    $global:vms = @($selected, $other)
    $global:tree = @($global:disk, $global:otherDisk)
    if ($Case -eq 'shared') { $other.Disks = @($global:disk) }
    if ($Case -eq 'checkpoint') { $selected.Checkpoints = @([pscustomobject]@{ Disks = @($global:disk) }) }
    if ($Case -eq 'other-checkpoint') { $other.Checkpoints = @([pscustomobject]@{ Disks = @($global:disk) }) }
    if ($Case -eq 'dependent') { $global:tree += $global:childDisk }
    if ($Case -eq 'outside') { $selected.Disks = @('F:\VMS\Templates\WS2025-Base.vhdx') }
    if ($Case -eq 'no-disk') { $selected.Disks = @(); $global:tree = @($global:otherDisk) }
    if ($Case -eq 'duplicate-disk') { $selected.Disks = @($global:disk, $global:disk.ToLowerInvariant()) }

    function Get-VM { [CmdletBinding()]param() $global:vms }
    function Get-VMHardDiskDrive {
        [CmdletBinding()]param($VM, $VMSnapshot)
        $paths = if ($VM) { $VM.Disks } else { $VMSnapshot.Disks }
        foreach ($path in $paths) { [pscustomobject]@{ Path = $path } }
    }
    function Get-VMSnapshot { [CmdletBinding()]param($VM) $VM.Checkpoints }
    function Get-CimInstance {
        [CmdletBinding()]param($ClassName, $Filter)
        [pscustomobject]@{ DriveType = $(if ($global:testCase -eq 'network') { 4 } else { 3 }) }
    }
    function Get-Item {
        [CmdletBinding()]param($LiteralPath, [switch]$Force)
        $attributes = if ($global:testCase -eq 'reparse' -and $LiteralPath -eq 'F:\VMS\Disks') {
            [IO.FileAttributes]::ReparsePoint
        } else { [IO.FileAttributes]::Normal }
        [pscustomobject]@{ Attributes = $attributes }
    }
    function Test-Path {
        [CmdletBinding()]param($LiteralPath, $PathType)
        if ($LiteralPath -like '*active-run.json') { return $global:testCase -eq 'active' }
        return $true
    }
    function Get-ChildItem {
        [CmdletBinding()]param($LiteralPath, [switch]$Force)
        foreach ($path in $global:tree) {
            [pscustomobject]@{ FullName = $path; Extension = '.vhdx'; PSIsContainer = $false; Attributes = [IO.FileAttributes]::Normal }
        }
    }
    function Get-VHD {
        [CmdletBinding()]param($Path)
        if ($global:testCase -eq 'unreadable') { throw 'Simulated disk inspection failure' }
        $parent = if ($Path -eq $global:childDisk) { $global:disk } else { $null }
        $attached = $global:testCase -eq 'mounted' -and $Path -eq $global:disk
        [pscustomobject]@{ ParentPath = $parent; Attached = $attached }
    }
    function Stop-VM {
        [CmdletBinding()]param($VM, [switch]$TurnOff, [switch]$Force)
        if ($global:testCase -eq 'stop-failure') { throw 'Simulated stop failure' }
        $VM.State = 'Off'
        if ($global:testCase -eq 'changed-after-stop') { $VM.Disks = @($global:otherDisk) }
    }
    function Remove-VM {
        [CmdletBinding()]param($VM, [switch]$Force)
        if ($global:testCase -notin @('success', 'multiple', 'no-disk', 'mounted', 'disk-failure')) { throw 'Unexpected VM removal' }
        $global:vms = @($global:vms | Where-Object Id -ne $VM.Id)
    }
    function Remove-Item {
        [CmdletBinding()]param($LiteralPath, [switch]$Force)
        if ($global:testCase -eq 'disk-failure') { throw 'Simulated disk removal failure' }
        if ($global:testCase -notin @('success', 'multiple') -or $LiteralPath -notin @($global:disk, $global:otherDisk)) {
            throw 'Unexpected disk removal'
        }
        $global:tree = @($global:tree | Where-Object { $_ -ne $LiteralPath })
    }
    $expectedDisks = @($selected.Disks)
    if ($Case -eq 'stale') { $expectedDisks = @('F:\VMS\Disks\OLD.vhdx') }
    $selectedRequests = @(@{ id = [string]$selected.Id; name = $selected.Name; disks = @($expectedDisks) })
    if ($Case -eq 'multiple') {
        $selectedRequests += @{ id = [string]$other.Id; name = $other.Name; disks = @($other.Disks) }
    }
    if ($Case -eq 'duplicate-vm') {
        $selectedRequests += @{ id = $selected.Id.ToString('N'); name = $selected.Name; disks = @($selected.Disks) }
    }
    $request = @{ vms = $selectedRequests } |
        ConvertTo-Json -Depth 5 -Compress
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($request))
    $global:LASTEXITCODE = 0
    & (Join-Path $PSScriptRoot '../scenarios/Remove-LabSelectedVMs.ps1') `
        -RequestBase64 $encoded -OutputPath $OutputPath -Confirmed
    exit $LASTEXITCODE
}

$shell = (Get-Process -Id $PID).Path
$path = [IO.Path]::GetTempFileName()
try {
    $cases = @{
        success = 'completed'
        multiple = 'completed'
        'no-disk' = 'completed'
        'duplicate-disk' = 'duplicate disk'
        'duplicate-vm' = 'duplicate VMs'
        stale = 'changed'
        outside = 'Only VHDX'
        shared = 'attached to another VM'
        checkpoint = 'has checkpoints'
        'other-checkpoint' = 'used by a checkpoint'
        dependent = 'depends on'
        unreadable = 'inspection failure'
        reparse = 'reparse point'
        network = 'local fixed disk'
        active = 'active'
        mutex = 'active'
        'stop-failure' = 'stop failure'
        'changed-after-stop' = 'disks changed'
        mounted = 'still attached'
        'disk-failure' = 'disk removal failure'
    }
    foreach ($name in $cases.Keys) {
        $heldMutex = $null
        try {
            if ($name -eq 'mutex') {
                $mutexName = if ($env:OS -eq 'Windows_NT') { 'Global\AzureHyperVLab-ScenarioRunner' } else { 'AzureHyperVLab-ScenarioRunner' }
                $heldMutex = [Threading.Mutex]::new($false, $mutexName)
                if (-not $heldMutex.WaitOne(0)) { throw 'Could not acquire test runner mutex.' }
            }
            & $shell -NoProfile -File $PSCommandPath -Case $name -OutputPath $path
            $code = $LASTEXITCODE
        }
        finally {
            if ($heldMutex) { $heldMutex.ReleaseMutex(); $heldMutex.Dispose() }
        }
        $result = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        if ($name -in @('success', 'multiple', 'no-disk')) {
            $expectedCount = if ($name -eq 'multiple') { 2 } else { 1 }
            $expectedDisks = if ($name -eq 'no-disk') { 0 } else { $expectedCount }
            if ($code -ne 0 -or $result.status -ne 'completed' -or
                @($result.removedVMs).Count -ne $expectedCount -or $result.removedVMs[0] -ne 'LAB-DC01' -or
                @($result.removedDisks).Count -ne $expectedDisks -or @($result.stoppedVMs).Count -ne 1) {
                throw "Unexpected successful removal result: $($result | ConvertTo-Json -Compress)"
            }
        }
        else {
            if ($code -ne 1 -or $result.status -ne 'failed' -or $result.message -notlike "*$($cases[$name])*") {
                throw "Unexpected result for ${name} (exit $code): $($result | ConvertTo-Json -Compress)"
            }
            $expectedRemovedVMs = if ($name -in @('mounted', 'disk-failure')) { 1 } else { 0 }
            if (@($result.removedVMs).Count -ne $expectedRemovedVMs -or @($result.removedDisks).Count -ne 0) {
                throw "Incorrect partial removal report for ${name}: $($result | ConvertTo-Json -Compress)"
            }
            if ($name -eq 'changed-after-stop' -and @($result.stoppedVMs).Count -ne 1) {
                throw 'A stopped VM was not reported after revalidation failed.'
            }
        }
    }
    Write-Host 'PASS: selected removal, safety refusals, active-run exclusion, and partial-result reporting'
}
finally {
    Remove-Item -LiteralPath $path -Force
    if (Test-Path -LiteralPath "$path.tmp") { Remove-Item -LiteralPath "$path.tmp" -Force }
}
