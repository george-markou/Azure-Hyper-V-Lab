[CmdletBinding()]
param([Parameter(Mandatory)][string]$OutputPath)

$ErrorActionPreference = 'Stop'
try {
    $vms = @(Get-VM -ErrorAction Stop | Sort-Object Name | ForEach-Object {
        $vm = $_
        $disks = @(Get-VMHardDiskDrive -VM $vm -ErrorAction Stop | ForEach-Object {
            if ($_.Path) { [string]$_.Path }
            else { "Physical or unavailable disk (disk number: $($_.DiskNumber))" }
        })
        [ordered]@{
            id = [string]$vm.Id
            name = [string]$vm.Name
            state = [string]$vm.State
            disks = $disks
        }
    })
    $result = @{ status = 'completed'; vms = $vms }
}
catch {
    $result = @{ status = 'failed'; message = $_.Exception.Message }
}
[System.IO.File]::WriteAllText($OutputPath, (ConvertTo-Json -InputObject $result -Depth 6), [System.Text.Encoding]::Unicode)
if ($result.status -eq 'failed') { exit 1 }
