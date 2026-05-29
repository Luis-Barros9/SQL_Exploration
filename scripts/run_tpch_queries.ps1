param(
    [string]$ContainerName = 'postgres-optd',
    [string]$OutputRoot = 'outputs/TpchLogicalPlans',
    [int[]]$Queries = 1..22,
    [switch]$CopySqlFiles = $true
)

$ErrorActionPreference = 'Stop'

$repoRoot = Resolve-Path (Join-Path $PSScriptRoot '..')
$sqlFilesDir = Join-Path $repoRoot 'sqlFiles'
$dataRoot = Join-Path $repoRoot 'data\TpchLogicalPlans'
$loader = 'scripts/load_memo_ndjson.py'
$restoreSql = '/tmp/sqlFiles/restore.sql'
$explorationSql = '/tmp/sqlFiles/exploration_optd_join_space.sql'

function Invoke-LoggedCommand {
    param(
        [string]$Label,
        [string]$OutputFile,
        [string]$Executable,
        [string[]]$Arguments,
        [string]$WorkingDirectory = $repoRoot
    )

    Add-Content -Path $OutputFile -Encoding utf8 -Value ""
    Add-Content -Path $OutputFile -Encoding utf8 -Value "=== $Label ==="
    Add-Content -Path $OutputFile -Encoding utf8 -Value "Command: $Executable $($Arguments -join ' ')"

    $stdoutFile = New-TemporaryFile
    $stderrFile = New-TemporaryFile
    try {
        $process = Start-Process `
            -FilePath $Executable `
            -ArgumentList $Arguments `
            -WorkingDirectory $WorkingDirectory `
            -NoNewWindow `
            -Wait `
            -PassThru `
            -RedirectStandardOutput $stdoutFile.FullName `
            -RedirectStandardError $stderrFile.FullName

        if (Test-Path $stdoutFile.FullName) {
            $stdoutText = Get-Content -Path $stdoutFile.FullName -Raw -ErrorAction SilentlyContinue
            if ($stdoutText) {
                Add-Content -Path $OutputFile -Encoding utf8 -Value $stdoutText
            }
        }

        if (Test-Path $stderrFile.FullName) {
            $stderrText = Get-Content -Path $stderrFile.FullName -Raw -ErrorAction SilentlyContinue
            if ($stderrText) {
                Add-Content -Path $OutputFile -Encoding utf8 -Value $stderrText
            }
        }

        $exitCode = $process.ExitCode
        Add-Content -Path $OutputFile -Encoding utf8 -Value "Exit code: $exitCode"
    }
    finally {
        Remove-Item $stdoutFile.FullName, $stderrFile.FullName -ErrorAction SilentlyContinue
    }

    return $exitCode -eq 0
}

if (-not (Test-Path $dataRoot)) {
    throw "TPCH logical plans directory not found: $dataRoot"
}

New-Item -ItemType Directory -Force -Path (Join-Path $repoRoot $OutputRoot) | Out-Null

if ($CopySqlFiles) {
    Write-Host "Copying sqlFiles into container $ContainerName"
    & docker cp $sqlFilesDir "$ContainerName`:/tmp/sqlFiles" | Out-Host
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to copy sqlFiles into container $ContainerName"
    }
}

$env:PGHOST = 'localhost'
$env:PGPORT = '5432'
$env:PGUSER = 'optd'
$env:PGPASSWORD = 'password'
$env:PGDATABASE = 'optd'

foreach ($query in $Queries) {
    $queryDir = Join-Path $dataRoot "Query$query"
    $outputFile = Join-Path $repoRoot (Join-Path $OutputRoot "query$query.txt")

    if (-not (Test-Path $queryDir)) {
        Set-Content -Path $outputFile -Encoding utf8 -Value "Query directory not found: $queryDir"
        continue
    }

    Set-Content -Path $outputFile -Encoding utf8 -Value "Query $query"
    Add-Content -Path $outputFile -Encoding utf8 -Value "Start: $(Get-Date -Format o)"

    $ok = Invoke-LoggedCommand -Label 'restore' -OutputFile $outputFile -Executable 'docker' -Arguments @('exec', $ContainerName, 'psql', '-U', 'optd', '-d', 'optd', '-f', $restoreSql)

    if ($ok) {
        $ok = Invoke-LoggedCommand -Label 'load memo ndjson' -OutputFile $outputFile -Executable 'python' -Arguments @($loader, '--dir', "data/TpchLogicalPlans/Query$query", '--docker', '--container', $ContainerName)
    }

    if ($ok) {
        $ok = Invoke-LoggedCommand -Label 'exploration' -OutputFile $outputFile -Executable 'docker' -Arguments @('exec', $ContainerName, 'psql', '-U', 'optd', '-d', 'optd', '-f', $explorationSql)
    }

    Add-Content -Path $outputFile -Encoding utf8 -Value "End: $(Get-Date -Format o)"
    Add-Content -Path $outputFile -Encoding utf8 -Value "Status: $(if ($ok) { 'ok' } else { 'failed' })"
}
