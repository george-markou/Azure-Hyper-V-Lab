$ErrorActionPreference = 'Stop'
$source = Get-Content -Raw (Join-Path $PSScriptRoot '../scenarios/Deploy-WebSqlScenario.ps1')
$tokens = $null
$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseInput($source, [ref]$tokens, [ref]$errors)
if ($errors.Count) { throw $errors }
$assignment = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq '$publicDesktop'
}, $true)
if (-not $assignment -or $assignment.Right.Extent.Text -ne "[Environment]::GetFolderPath('CommonDesktopDirectory')") {
    throw 'The web shortcut must use the common desktop directory.'
}
$statements = $assignment.Parent.Statements
$index = [Array]::IndexOf($statements, $assignment)
if ($index -lt 0 -or $index + 3 -ge $statements.Count) { throw 'Web shortcut setup is incomplete.' }
$text = $statements[$index..($index + 3)].Extent.Text -join "`n"
$text = $text.Replace("[Environment]::GetFolderPath('CommonDesktopDirectory')", '$testPublicDesktop')
$setup = [scriptblock]::Create($text)
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('lab-web-shortcut-' + [guid]::NewGuid().ToString('N'))
try {
    New-Item -Path $root -ItemType Directory | Out-Null
    $testPublicDesktop = $root
    foreach ($attempt in 1..2) {
        & $setup
        $shortcut = Join-Path $root 'Zava - Meals and Greens.url'
        $lines = @(Get-Content -LiteralPath $shortcut)
        if ($lines.Count -ne 2 -or $lines[0] -ne '[InternetShortcut]' -or $lines[1] -ne 'URL=http://localhost:8080/') {
            throw 'The public desktop shortcut does not open the local web app.'
        }
    }
    $testPublicDesktop = ''
    try { & $setup; throw 'An empty public desktop path was accepted.' }
    catch { if ($_.Exception.Message -notlike '*public desktop path could not be resolved*') { throw } }
    $testPublicDesktop = Join-Path $root 'missing'
    try { & $setup; throw 'A shortcut write failure was accepted.' }
    catch { if ($_.FullyQualifiedErrorId -notlike 'GetContentWriterDirectoryNotFoundError,*') { throw } }
    Write-Host 'PASS: public desktop shortcut opens the app and reports setup failures'
}
finally {
    if (Test-Path -LiteralPath $root) { Remove-Item -LiteralPath $root -Recurse -Force }
}
