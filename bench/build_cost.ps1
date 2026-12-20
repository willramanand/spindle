<#
.SYNOPSIS
    Measures Spindle package and consumer build costs using pinned Agni 0.9.0.
.DESCRIPTION
    Uses isolated temporary cache/build directories under .agni/bench-build-cost/
    with --no-daemon so cold and warm no-op timings do not contaminate or read
    the developer's default .agni/compiler cache. Cleans up all temporary
    directories before exiting.
#>
[CmdletBinding()]
param(
    [int[]]$SystemCounts = @(1, 10, 100),
    [switch]$KeepTemp
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$Agni = Join-Path $RepoRoot ".toolchain\agni-0.9.0\dist\bin\agni.exe"
$WorkRoot = Join-Path $RepoRoot ".agni\bench-build-cost"

if (-not (Test-Path -LiteralPath $Agni)) {
    throw "Pinned Agni compiler not found at: $Agni"
}

function Invoke-TimedAgni {
    param(
        [Parameter(Mandatory = $true)][string[]]$ArgsList,
        [Parameter(Mandatory = $true)][string]$Label,
        [string]$WorkingDirectory = $RepoRoot
    )
    Push-Location -LiteralPath $WorkingDirectory
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $output = & $Agni @ArgsList 2>&1
        $exitCode = $LASTEXITCODE
        $sw.Stop()
        if ($exitCode -ne 0) {
            $joined = ($output | Out-String).Trim()
            throw "Command failed ($Label, exit=$exitCode): $Agni $($ArgsList -join ' ')`n$joined"
        }
        return [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
    }
    finally {
        $ErrorActionPreference = $prevPref
        Pop-Location
    }
}

function New-ConsumerPackage {
    param(
        [Parameter(Mandatory = $true)][string]$Dir,
        [Parameter(Mandatory = $true)][int]$Count,
        [Parameter(Mandatory = $true)][string]$SpindleRelPath
    )
    $srcDir = Join-Path $Dir "src"
    New-Item -ItemType Directory -Force -Path $srcDir | Out-Null

    $pkgName = "spindle_consumer_$Count"
    $manifest = @"
[package]
name = "$pkgName"
version = "0.1.0"
entry = "src/main.agni"

[dependencies]
spindle = { path = "$SpindleRelPath" }
"@
    Set-Content -LiteralPath (Join-Path $Dir "agni.toml") -Value $manifest -Encoding UTF8

    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine("/// Generated build-cost consumer with $Count distinct system registrations.")
    [void]$sb.AppendLine("module $pkgName;")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("import spindle::{Commands, EcsError, PhaseId, Schedule, SystemDecl, SystemId, World};")
    [void]$sb.AppendLine("import std::collection::ArrayList;")
    [void]$sb.AppendLine("import std::string::{String, StringView};")
    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("fn make_decl(name: StringView, phase: PhaseId, write_id: u32): SystemDecl {")
    [void]$sb.AppendLine("    var writes = ArrayList<u32>.new();")
    [void]$sb.AppendLine("    writes.push(write_id);")
    [void]$sb.AppendLine("    return SystemDecl {")
    [void]$sb.AppendLine("        id: SystemId { raw: 0 },")
    [void]$sb.AppendLine("        name: String.from(name),")
    [void]$sb.AppendLine("        phase: phase,")
    [void]$sb.AppendLine("        read_components: ArrayList<u32>.new(),")
    [void]$sb.AppendLine("        write_components: move writes,")
    [void]$sb.AppendLine("        read_resources: ArrayList<u32>.new(),")
    [void]$sb.AppendLine("        write_resources: ArrayList<u32>.new(),")
    [void]$sb.AppendLine("        uses_commands: false,")
    [void]$sb.AppendLine("        is_exclusive: false,")
    [void]$sb.AppendLine("        after: ArrayList<SystemId>.new(),")
    [void]$sb.AppendLine("        before: ArrayList<SystemId>.new(),")
    [void]$sb.AppendLine("    };")
    [void]$sb.AppendLine("}")
    [void]$sb.AppendLine("")

    for ($i = 0; $i -lt $Count; $i++) {
        [void]$sb.AppendLine("struct Comp$i {")
        [void]$sb.AppendLine("    value: u32;")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("type KernelFn$i = fn(&mut Comp$i, &u32);")
        [void]$sb.AppendLine("")
        [void]$sb.AppendLine("fn kernel_$i(c: &mut Comp$i, delta: &u32) {")
        [void]$sb.AppendLine("    c.value += *delta + $i;")
        [void]$sb.AppendLine("}")
        [void]$sb.AppendLine("")
    }

    [void]$sb.AppendLine("/// Entry point registering, compiling, and running $Count distinct systems.")
    [void]$sb.AppendLine("fn main(): i32 {")
    [void]$sb.AppendLine("    var world = World.create();")
    [void]$sb.AppendLine("    var sched = Schedule.new(world.world_id());")
    [void]$sb.AppendLine('    let p0 = match sched.add_phase("tick", true) {')
    [void]$sb.AppendLine("        ok(p) => p,")
    [void]$sb.AppendLine("        err(_) => {")
    [void]$sb.AppendLine("            return 1;")
    [void]$sb.AppendLine("        },")
    [void]$sb.AppendLine("    };")
    [void]$sb.AppendLine("")

    for ($i = 0; $i -lt $Count; $i++) {
        [void]$sb.AppendLine("    let cid_$i = match world.register_component<Comp$i>() {")
        [void]$sb.AppendLine("        ok(c) => c,")
        [void]$sb.AppendLine("        err(_) => {")
        [void]$sb.AppendLine("            return 2;")
        [void]$sb.AppendLine("        },")
        [void]$sb.AppendLine("    };")
        [void]$sb.AppendLine("    match world.create_one(Comp$i { value: $i }) {")
        [void]$sb.AppendLine("        ok(_) => {},")
        [void]$sb.AppendLine("        err(_) => {")
        [void]$sb.AppendLine("            return 3;")
        [void]$sb.AppendLine("        },")
        [void]$sb.AppendLine("    }")
        [void]$sb.AppendLine("    let _sys_$i = match sched.add_system(")
        [void]$sb.AppendLine("        make_decl(`"sys_$i`", p0, cid_$i.raw),")
        [void]$sb.AppendLine("        new fn [](w: &mut World, _cmds: &mut Commands): Result<void, EcsError> {")
        [void]$sb.AppendLine("            var q = try w.prepare_write<Comp$i>();")
        [void]$sb.AppendLine("            let delta: u32 = 1;")
        [void]$sb.AppendLine("            try w.each_write<Comp$i, u32, KernelFn$i>(&mut q, &delta, kernel_$i);")
        [void]$sb.AppendLine("            return ok();")
        [void]$sb.AppendLine("        },")
        [void]$sb.AppendLine("    ) {")
        [void]$sb.AppendLine("        ok(s) => s,")
        [void]$sb.AppendLine("        err(_) => {")
        [void]$sb.AppendLine("            return 4;")
        [void]$sb.AppendLine("        },")
        [void]$sb.AppendLine("    };")
    }

    [void]$sb.AppendLine("")
    [void]$sb.AppendLine("    match sched.compile() {")
    [void]$sb.AppendLine("        ok() => {},")
    [void]$sb.AppendLine("        err(_) => {")
    [void]$sb.AppendLine("            return 5;")
    [void]$sb.AppendLine("        },")
    [void]$sb.AppendLine("    }")
    [void]$sb.AppendLine("    match sched.run(&mut world) {")
    [void]$sb.AppendLine("        ok(_) => {")
    [void]$sb.AppendLine("            return 0;")
    [void]$sb.AppendLine("        },")
    [void]$sb.AppendLine("        err(_) => {")
    [void]$sb.AppendLine("            return 6;")
    [void]$sb.AppendLine("        },")
    [void]$sb.AppendLine("    }")
    [void]$sb.AppendLine("}")

    Set-Content -LiteralPath (Join-Path $srcDir "main.agni") -Value $sb.ToString() -Encoding UTF8
    return $pkgName
}

if (Test-Path -LiteralPath $WorkRoot) {
    Remove-Item -Recurse -Force -LiteralPath $WorkRoot
}
New-Item -ItemType Directory -Force -Path $WorkRoot | Out-Null

try {
    # 1. Spindle package measurements
    $spindleManifest = Join-Path $RepoRoot "agni.toml"
    $spindleCheckCache = Join-Path $WorkRoot "spindle-check-cache"
    $spindleTestCache = Join-Path $WorkRoot "spindle-test-cache"
    $spindleTestBuild = Join-Path $WorkRoot "spindle-test-build"

    $spindleColdCheckMs = Invoke-TimedAgni -Label "spindle cold check" -ArgsList @(
        "check", "--manifest-path", $spindleManifest,
        "--cache-dir", $spindleCheckCache, "--no-daemon"
    )
    $spindleWarmCheckMs = Invoke-TimedAgni -Label "spindle warm check" -ArgsList @(
        "check", "--manifest-path", $spindleManifest,
        "--cache-dir", $spindleCheckCache, "--no-daemon"
    )
    $spindleColdTestRelMs = Invoke-TimedAgni -Label "spindle cold test --release" -ArgsList @(
        "test", "--manifest-path", $spindleManifest, "--release",
        "--cache-dir", $spindleTestCache, "--build-dir", $spindleTestBuild, "--no-daemon"
    )

    # 2. Generated consumer packages (1, 10, 100 distinct system registrations)
    $consumerRows = @()
    foreach ($n in $SystemCounts) {
        $consumerDir = Join-Path $WorkRoot "consumer_$n"
        $pkgName = New-ConsumerPackage -Dir $consumerDir -Count $n -SpindleRelPath "../../.."
        $manifest = Join-Path $consumerDir "agni.toml"
        $checkCache = Join-Path $consumerDir "check-cache"
        $relCache = Join-Path $consumerDir "rel-cache"
        $relBuild = Join-Path $consumerDir "rel-build"

        $null = Invoke-TimedAgni -Label "consumer($n) fetch" -WorkingDirectory $consumerDir -ArgsList @(
            "fetch", "--manifest-path", $manifest, "--offline"
        )
        $coldCheckMs = Invoke-TimedAgni -Label "consumer($n) cold check" -WorkingDirectory $consumerDir -ArgsList @(
            "check", "--manifest-path", $manifest,
            "--cache-dir", $checkCache, "--no-daemon"
        )
        $coldBuildMs = Invoke-TimedAgni -Label "consumer($n) cold build --release" -WorkingDirectory $consumerDir -ArgsList @(
            "build", "--manifest-path", $manifest, "--release",
            "--cache-dir", $relCache, "--build-dir", $relBuild, "--no-daemon"
        )
        $warmBuildMs = Invoke-TimedAgni -Label "consumer($n) warm build --release" -WorkingDirectory $consumerDir -ArgsList @(
            "build", "--manifest-path", $manifest, "--release",
            "--cache-dir", $relCache, "--build-dir", $relBuild, "--no-daemon"
        )

        $exePath = Join-Path $relBuild "release\$pkgName.exe"
        if (-not (Test-Path -LiteralPath $exePath)) {
            $found = Get-ChildItem -Recurse -Path $relBuild -Filter "$pkgName.exe" | Select-Object -First 1
            if ($null -eq $found) {
                throw "Release binary not found for $pkgName under $relBuild"
            }
            $exePath = $found.FullName
        }
        $binBytes = (Get-Item -LiteralPath $exePath).Length

        $consumerRows += [pscustomobject]@{
            Systems      = $n
            ColdCheckMs  = $coldCheckMs
            ColdBuildMs  = $coldBuildMs
            WarmBuildMs  = $warmBuildMs
            BinaryBytes  = $binBytes
        }
    }

    # 3. Output clean markdown tables
    Write-Output "### Spindle Package Build Cost"
    Write-Output ""
    Write-Output "| Operation | Time (ms) |"
    Write-Output "|---|---:|"
    Write-Output ("| Cold ``check`` | {0:N1} |" -f $spindleColdCheckMs)
    Write-Output ("| Warm no-op ``check`` | {0:N1} |" -f $spindleWarmCheckMs)
    Write-Output ("| Cold ``test --release`` | {0:N1} |" -f $spindleColdTestRelMs)
    Write-Output ""
    Write-Output "### Consumer Package Build Cost (Distinct System Registrations)"
    Write-Output ""
    Write-Output "| Systems | Cold ``check`` (ms) | Cold ``build --release`` (ms) | Warm no-op ``build --release`` (ms) | Release Binary (bytes) |"
    Write-Output "|---:|---:|---:|---:|---:|"
    foreach ($row in $consumerRows) {
        Write-Output ("| {0} | {1:N1} | {2:N1} | {3:N1} | {4:N0} |" -f $row.Systems, $row.ColdCheckMs, $row.ColdBuildMs, $row.WarmBuildMs, $row.BinaryBytes)
    }
}
finally {
    if (-not $KeepTemp -and (Test-Path -LiteralPath $WorkRoot)) {
        Remove-Item -Recurse -Force -LiteralPath $WorkRoot
    }
}
