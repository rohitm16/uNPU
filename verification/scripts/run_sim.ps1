<#
.SYNOPSIS
    Reproducible RTL verification runner for the Micro-NPU (uNPU / npu_top) repository.
.DESCRIPTION
    Compiles the seven canonical RTL sources in dependency order against one or
    all nine Verilog testbenches, executes simulation inside an ignored build
    directory (verification/build/), enforces execution timeouts, saves clean
    compile/simulation logs, and validates logs strictly for failures and pass
    banners (never trusting exit code 0 alone).
.EXAMPLE
    .\verification\scripts\run_sim.ps1 -Test all
    .\verification\scripts\run_sim.ps1 -Test tb_unpu_top -Simulator iverilog
    .\verification\scripts\run_sim.ps1 -List
#>

[CmdletBinding()]
param(
    [string]$Test = "all",
    [ValidateSet("auto", "iverilog", "xsim")]
    [string]$Simulator = "auto",
    [int]$TimeoutSec = 60,
    [switch]$List,
    [switch]$Clean
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot  = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$RtlDir    = Join-Path $RepoRoot "rtl"
$TbDir     = Join-Path $RepoRoot "verification\tb"
$BuildRoot = Join-Path $RepoRoot "verification\build"

# Canonical compilation order (leaf modules -> top wrapper)
$RtlFiles = @(
    "unpu_pe_array.v",
    "unpu_acc_bank.v",
    "unpu_csr_bank.v",
    "unpu_dma_engine.v",
    "unpu_apb_slave.v",
    "unpu_top.v",
    "npu_top.v"
)

# Registered testbenches (Top module, DUT, strict pass-banner regex)
$Testbenches = @(
    [pscustomobject]@{ Name = "tb_unpu_top";               File = "tb_unpu_top.v";               Top = "tb_unpu_top";               Dut = "unpu_top";       PassRegex = "RESULT:\s*ALL\s+11\s+TOP-LEVEL SYSTEM TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_top_reset_propagation";  File = "tb_top_reset_propagation.v";  Top = "tb_top_reset_propagation";  Dut = "npu_top";        PassRegex = "VERDICT:\s*CONFIRMED!" },
    [pscustomobject]@{ Name = "tb_unpu_dma_engine";        File = "tb_unpu_dma_engine.v";        Top = "tb_unpu_dma_engine";        Dut = "unpu_dma_engine";PassRegex = "RESULT:\s*ALL\s+5\s+TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_unpu_apb_slave";         File = "tb_unpu_apb_slave.v";         Top = "tb_unpu_apb_slave";         Dut = "unpu_apb_slave"; PassRegex = "RESULT:\s*ALL\s+9\s+TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_unpu_csr_bank";          File = "tb_unpu_csr_bank.v";          Top = "tb_unpu_csr_bank";          Dut = "unpu_csr_bank";  PassRegex = "RESULT:\s*ALL\s+5\s+TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_unpu_acc_bank";          File = "tb_unpu_acc_bank.v";          Top = "tb_unpu_acc_bank";          Dut = "unpu_acc_bank";  PassRegex = "RESULT:\s*ALL\s+4\s+TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_unpu_pe_array";          File = "tb_unpu_pe_array.v";          Top = "tb_unpu_pe_array";          Dut = "unpu_pe_array";  PassRegex = "RESULT:\s*ALL\s+3\s+TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_systolic_array";         File = "tb_systolic_array.v";         Top = "tb_systolic_array";         Dut = "unpu_pe_array";  PassRegex = "RESULT:\s*ALL\s+26\s+TESTS PASSED" },
    [pscustomobject]@{ Name = "tb_pe_array_edge_cases";    File = "tb_pe_array_edge_cases.v";    Top = "tb_pe_array_edge_cases";    Dut = "unpu_pe_array";  PassRegex = "RESULT:\s*ALL\s+14\s+EXHAUSTIVE EDGE-CASE TESTS PASSED" }
)

if ($List) {
    Write-Output "Available testbenches (relative to verification/tb/):"
    $Testbenches | Select-Object Name, Dut, @{ Name = "Path"; Expression = { "verification/tb/$($_.File)" } } | Format-Table -AutoSize
    exit 0
}

if ($Clean) {
    if (Test-Path $BuildRoot) {
        Remove-Item -LiteralPath $BuildRoot -Recurse -Force
        Write-Output "Cleaned build directory: $BuildRoot"
    } else {
        Write-Output "Build directory already absent: $BuildRoot"
    }
    if ([string]::IsNullOrWhiteSpace($Test) -or $Test -eq "clean") {
        exit 0
    }
}

# Verify canonical RTL files exist
$RtlPaths = @()
foreach ($rf in $RtlFiles) {
    $full = Join-Path $RtlDir $rf
    if (-not (Test-Path -LiteralPath $full)) {
        Write-Error "Missing canonical RTL file: $full"
        exit 1
    }
    $RtlPaths += $full
}

# Select testbenches
if ($Test -eq "all") {
    $Selected = $Testbenches
} else {
    $norm = $Test -replace '\.v$', ''
    $Selected = @($Testbenches | Where-Object { $_.Name -eq $norm -or $_.File -eq $Test })
    if ($Selected.Count -eq 0) {
        Write-Error "Unknown testbench '$Test'. Run with -List to inspect valid names."
        exit 1
    }
}

foreach ($tb in $Selected) {
    $tbPath = Join-Path $TbDir $tb.File
    if (-not (Test-Path -LiteralPath $tbPath)) {
        Write-Error "Missing testbench file: $tbPath"
        exit 1
    }
}

function Find-ToolBinary {
    param(
        [string]$CommandName,
        [string[]]$ExtraDirs
    )
    $cmd = Get-Command $CommandName -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    foreach ($dir in $ExtraDirs) {
        if ([string]::IsNullOrWhiteSpace($dir)) { continue }
        foreach ($ext in @(".exe", ".bat", "")) {
            $cand = Join-Path $dir "$CommandName$ext"
            if (Test-Path -LiteralPath $cand) { return $cand }
        }
    }
    return $null
}

function Resolve-Simulator {
    param([string]$Requested)

    $ivSearchDirs = @(
        (Join-Path $env:LOCALAPPDATA "Programs\iverilog\bin"),
        "C:\iverilog\bin",
        "C:\Program Files\iverilog\bin"
    )

    $ivPath    = Find-ToolBinary -CommandName "iverilog" -ExtraDirs $ivSearchDirs
    $vvpPath   = Find-ToolBinary -CommandName "vvp"      -ExtraDirs $ivSearchDirs
    $xvlogPath = Find-ToolBinary -CommandName "xvlog"    -ExtraDirs @()
    $xelabPath = Find-ToolBinary -CommandName "xelab"    -ExtraDirs @()
    $xsimPath  = Find-ToolBinary -CommandName "xsim"     -ExtraDirs @()

    if ($Requested -eq "iverilog") {
        if ($ivPath -and $vvpPath) {
            return [pscustomobject]@{ Kind = "iverilog"; Compile = $ivPath; Sim = $vvpPath; Elab = $null }
        }
        return $null
    }
    if ($Requested -eq "xsim") {
        if ($xvlogPath -and $xelabPath -and $xsimPath) {
            return [pscustomobject]@{ Kind = "xsim"; Compile = $xvlogPath; Elab = $xelabPath; Sim = $xsimPath }
        }
        return $null
    }

    # Auto mode: prefer Icarus Verilog for portability, then Vivado XSim
    if ($ivPath -and $vvpPath) {
        return [pscustomobject]@{ Kind = "iverilog"; Compile = $ivPath; Sim = $vvpPath; Elab = $null }
    }
    if ($xvlogPath -and $xelabPath -and $xsimPath) {
        return [pscustomobject]@{ Kind = "xsim"; Compile = $xvlogPath; Elab = $xelabPath; Sim = $xsimPath }
    }
    return $null
}

$SimTool = Resolve-Simulator -Requested $Simulator
if (-not $SimTool) {
    Write-Warning ("No compatible Verilog simulator found (checked iverilog/vvp and Vivado xvlog/xelab/xsim).`n" +
                   "Install Icarus Verilog (https://bleyer.org/icarus/) or add Vivado XSim bin/ to PATH, then re-run.")
    exit 2
}

function Invoke-ProcessWithTimeout {
    param(
        [string]$Executable,
        [string[]]$Arguments,
        [string]$WorkingDirectory,
        [string]$LogPath,
        [int]$TimeoutSeconds
    )

    $quoted = foreach ($a in $Arguments) {
        if ($a -match '[\s"]') { '"' + ($a -replace '"', '\"') + '"' } else { $a }
    }
    $argStr = $quoted -join " "

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Executable
    $psi.Arguments = $argStr
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true

    $exeDir = Split-Path -Parent $Executable
    $currentPath = $env:PATH
    if (($currentPath -split ';') -notcontains $exeDir) {
        $psi.EnvironmentVariables["PATH"] = "$exeDir;$currentPath"
    }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi

    [void]$proc.Start()
    $proc.StandardInput.Close()
    $outTask = $proc.StandardOutput.ReadToEndAsync()
    $errTask = $proc.StandardError.ReadToEndAsync()

    $finished = $proc.WaitForExit($TimeoutSeconds * 1000)
    if (-not $finished) {
        try { $proc.Kill() } catch {}
        $proc.WaitForExit()
    } else {
        $proc.WaitForExit()
    }
    $exitCode = if ($finished) { $proc.ExitCode } else { 124 }
    $outText = $outTask.GetAwaiter().GetResult()
    $errText = $errTask.GetAwaiter().GetResult()
    if ($null -eq $outText) { $outText = "" }
    if ($null -eq $errText) { $errText = "" }

    $combined = ($outText.TrimEnd() + "`n" + $errText.TrimEnd()).Trim()
    Set-Content -LiteralPath $LogPath -Value $combined -Encoding UTF8

    return [pscustomobject]@{
        ExitCode = $exitCode
        TimedOut = (-not $finished)
        Output   = $combined
    }
}

$FailRegex = '(\[FAIL\]|\[MISMATCH\]|\[ERROR\]|\[TIMEOUT\]|ERRORS detected|TESTS FAILED|VERDICT:\s*FAILED|Errors\s*:\s*[1-9]\d*|\$fatal|\bFatal:)'
$Results = @()
$AnyFailure = $false

New-Item -ItemType Directory -Path $BuildRoot -Force | Out-Null
Write-Output "Using simulator: $($SimTool.Kind) ($($SimTool.Compile))"

foreach ($tb in $Selected) {
    $tbPath = Join-Path $TbDir $tb.File
    $tbBuild = Join-Path $BuildRoot $tb.Name
    if (Test-Path -LiteralPath $tbBuild) {
        Remove-Item -LiteralPath $tbBuild -Recurse -Force
    }
    New-Item -ItemType Directory -Path $tbBuild -Force | Out-Null

    $compileLog = Join-Path $tbBuild "compile.log"
    $simLog     = Join-Path $tbBuild "sim.log"

    $compileStatus = "FAIL"
    $simStatus     = "SKIP"
    $overall       = "FAIL"
    $detail        = ""

    if ($SimTool.Kind -eq "iverilog") {
        $vvpOut = Join-Path $tbBuild "$($tb.Top).vvp"
        $compileArgs = @("-g2005-sv", "-Wall", "-s", $tb.Top, "-o", $vvpOut) + $RtlPaths + @($tbPath)
        $cRes = Invoke-ProcessWithTimeout -Executable $SimTool.Compile -Arguments $compileArgs -WorkingDirectory $tbBuild -LogPath $compileLog -TimeoutSeconds $TimeoutSec
        if ($cRes.ExitCode -eq 0 -and -not $cRes.TimedOut -and (Test-Path -LiteralPath $vvpOut)) {
            $compileStatus = "PASS"
            $sRes = Invoke-ProcessWithTimeout -Executable $SimTool.Sim -Arguments @($vvpOut) -WorkingDirectory $tbBuild -LogPath $simLog -TimeoutSeconds $TimeoutSec
        } else {
            $detail = if ($cRes.TimedOut) { "Compilation timeout" } else { "iverilog exit $($cRes.ExitCode)" }
            $sRes = $null
        }
    } else {
        # Vivado XSim flow: xvlog -> xelab -> xsim
        $xvArgs = @("-work", "work", "-relax") + $RtlPaths + @($tbPath)
        $cRes = Invoke-ProcessWithTimeout -Executable $SimTool.Compile -Arguments $xvArgs -WorkingDirectory $tbBuild -LogPath $compileLog -TimeoutSeconds $TimeoutSec
        if ($cRes.ExitCode -eq 0 -and -not $cRes.TimedOut) {
            $snap = "$($tb.Top)_sim"
            $elabLog = Join-Path $tbBuild "elab.log"
            $eArgs = @("-debug", "off", "work.$($tb.Top)", "-s", $snap)
            $eRes = Invoke-ProcessWithTimeout -Executable $SimTool.Elab -Arguments $eArgs -WorkingDirectory $tbBuild -LogPath $elabLog -TimeoutSeconds $TimeoutSec
            if ($eRes.ExitCode -eq 0 -and -not $eRes.TimedOut) {
                $compileStatus = "PASS"
                $xArgs = @($snap, "--runall", "--nolog")
                $sRes = Invoke-ProcessWithTimeout -Executable $SimTool.Sim -Arguments $xArgs -WorkingDirectory $tbBuild -LogPath $simLog -TimeoutSeconds $TimeoutSec
            } else {
                $detail = if ($eRes.TimedOut) { "Elaboration timeout" } else { "xelab exit $($eRes.ExitCode)" }
                $sRes = $null
            }
        } else {
            $detail = if ($cRes.TimedOut) { "Compilation timeout" } else { "xvlog exit $($cRes.ExitCode)" }
            $sRes = $null
        }
    }

    if ($null -ne $sRes) {
        if ($sRes.TimedOut) {
            $simStatus = "TIMEOUT"
            $detail = "Simulation exceeded ${TimeoutSec}s timeout"
        } elseif ($sRes.ExitCode -ne 0) {
            $simStatus = "RUNTIME_ERR"
            $detail = "Simulator exit code $($sRes.ExitCode)"
        } else {
            $simStatus = "DONE"
            $hasFail = ($sRes.Output -match $FailRegex)
            $hasPass = ($sRes.Output -match $tb.PassRegex)
            if ($tb.Name -eq "tb_top_reset_propagation") {
                $hasPass = $hasPass -and ($sRes.Output -match 'Errors\s*:\s*0\b')
            }
            if (-not $hasFail -and $hasPass) {
                $overall = "PASS"
                $detail = "Verified explicit pass banner with 0 errors"
            } elseif ($hasFail) {
                $detail = "Assertion/check failure detected in sim.log"
            } else {
                $detail = "Pass banner '$($tb.PassRegex)' not found in sim.log"
            }
        }
    }

    if ($overall -ne "PASS") {
        $AnyFailure = $true
    }

    $Results += [pscustomobject]@{
        Testbench   = $tb.Name
        DUT         = $tb.Dut
        Compilation = $compileStatus
        Simulation  = $simStatus
        Result      = $overall
        Notes       = $detail
    }
}

Write-Output ""
$Results | Format-Table -AutoSize
Write-Output "Build artifacts and logs stored under: $BuildRoot"

if ($AnyFailure) {
    exit 1
}
exit 0
