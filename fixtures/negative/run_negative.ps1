Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$repoRoot = Resolve-Path (Join-Path $scriptDir '..\..')
$agni = Join-Path $repoRoot '.toolchain\agni-0.9.0\dist\bin\agni.exe'

if (-not (Test-Path $agni)) {
    throw "Pinned Agni toolchain not found at: $agni"
}

$fixtures = @(
    @{
        File = 'escape_slice.agni'
        ExpectedCode = 'E0204'
        ExpectedMessage = 'returned reference must borrow from input'
        ExpectedStage = 'ownership'
        ExpectedStageStatus = 'failed'
    },
    @{
        File = 'mutate_during_borrow.agni'
        ExpectedCode = 'E0202'
        ExpectedMessage = 'access conflicts with shared loan'
        ExpectedStage = 'ownership'
        ExpectedStageStatus = 'failed'
    },
    @{
        File = 'write_through_read.agni'
        ExpectedCode = 'E0104'
        ExpectedMessage = 'cannot assign through an immutable place'
        ExpectedStage = 'types'
        ExpectedStageStatus = 'failed'
    },
    @{
        File = 'retain_ref_in_struct.agni'
        ExpectedCode = 'E0204'
        ExpectedMessage = 'borrowed references can only be stored in ref struct fields'
        ExpectedStage = 'types'
        ExpectedStageStatus = 'failed'
    }
)

$failures = 0

:fixtureLoop foreach ($item in $fixtures) {
    $path = Join-Path $scriptDir $item.File
    $prevEap = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $raw = & $agni check $path --format json 2>&1
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $jsonText = ($raw | Out-String).Trim()

    if ($exitCode -eq 0) {
        Write-Host "FAIL $($item.File): expected non-zero exit code, got 0"
        $failures++
        continue
    }

    try {
        $report = $jsonText | ConvertFrom-Json
    } catch {
        Write-Host "FAIL $($item.File): failed to parse JSON output: $jsonText"
        $failures++
        continue
    }

    if (-not $report.diagnostics -or $report.diagnostics.Count -eq 0) {
        Write-Host "FAIL $($item.File): no diagnostics emitted"
        $failures++
        continue
    }

    $codes = @($report.diagnostics | ForEach-Object { $_.code })
    foreach ($code in $codes) {
        if ($code -match '^E00[0-9]{2}$') {
            Write-Host "FAIL $($item.File): unexpected parse error $code"
            $failures++
            continue fixtureLoop
        }
        if ($code -eq 'E0112') {
            Write-Host "FAIL $($item.File): unexpected import error E0112"
            $failures++
            continue fixtureLoop
        }
    }

    $unexpected = @($report.diagnostics | Where-Object {
        $_.severity -eq 'error' -and $_.code -ne $item.ExpectedCode
    })
    if ($unexpected.Count -gt 0) {
        $unexpectedSummary = ($unexpected | ForEach-Object { "$($_.code): $($_.message)" }) -join '; '
        Write-Host "FAIL $($item.File): unexpected error diagnostic(s) [$unexpectedSummary]"
        $failures++
        continue
    }

    $matched = $report.diagnostics | Where-Object {
        $_.code -eq $item.ExpectedCode -and $_.message -like "*$($item.ExpectedMessage)*"
    } | Select-Object -First 1

    if (-not $matched) {
        $actualSummary = ($report.diagnostics | ForEach-Object { "$($_.code): $($_.message)" }) -join '; '
        Write-Host "FAIL $($item.File): expected $($item.ExpectedCode) ('$($item.ExpectedMessage)'), got [$actualSummary]"
        $failures++
        continue
    }

    $stageVal = $report.checks.$($item.ExpectedStage)
    if ($stageVal -ne $item.ExpectedStageStatus) {
        Write-Host "FAIL $($item.File): expected checks.$($item.ExpectedStage) == '$($item.ExpectedStageStatus)', got '$stageVal'"
        $failures++
        continue
    }

    Write-Host "PASS $($item.File): $($matched.code) ($($item.ExpectedStage)=$stageVal)"
}

if ($failures -gt 0) {
    exit 1
}

Write-Host "NEGATIVE FIXTURES: OK ($($fixtures.Count)/$($fixtures.Count))"
exit 0
