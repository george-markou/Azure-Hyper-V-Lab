$ErrorActionPreference = 'Stop'
$directory = Join-Path $PSScriptRoot '../dsc'
$source = Get-Content -LiteralPath (Join-Path $directory 'DSCInstallWindowsFeatures.ps1') -Raw
$archive = [System.IO.Compression.ZipFile]::OpenRead((Join-Path $directory 'DSCInstallWindowsFeatures.zip'))
try {
    $entry = $archive.GetEntry('DSCInstallWindowsFeatures.ps1')
    if (-not $entry) { throw 'DSC archive is missing the configuration.' }
    $reader = [System.IO.StreamReader]::new($entry.Open())
    try { $packaged = $reader.ReadToEnd() }
    finally { $reader.Dispose() }
}
finally { $archive.Dispose() }

if ($source.Replace("`r`n", "`n").TrimEnd() -cne $packaged.Replace("`r`n", "`n").TrimEnd()) {
    throw 'DSC archive does not match the configuration source.'
}
if ($packaged -match '(?im)^\s*Name\s*=\s*["'']Containers["'']') {
    throw 'DSC configuration must not install the Containers feature.'
}
Write-Host 'PASS: deployed DSC matches source and does not install Containers'
