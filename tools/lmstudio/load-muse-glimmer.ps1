<#
.SYNOPSIS
    Load a model in LM Studio on the Windows host, using tools/lmstudio/models.json.

.DESCRIPTION
    Reads the load descriptor from models.json (in this script's directory)
    and runs the local `lms` CLI with the descriptor's contextLength,
    gpuOffload, and parallel values. This script is Windows-only and runs
    on the LM Studio host itself (10.89.12.50); it is never invoked from
    the Linux Makefile.

    Before a real load, the script checks whether the selected model is
    already running (via `lms ps --json`, matched on the exact
    `identifier` field). If it is already running, or if the running
    state cannot be determined, the script fails safely without
    unloading or replacing the instance. -EstimateOnly is a read-only
    dry run and skips this check.

    Flash Attention is not settable via `lms load` flags; confirm it in
    the LM Studio UI before loading. The CUDA runtime is preserved as-is
    and is not changed here.

.PARAMETER ModelId
    Model id to load. Defaults to the first entry in models.json.

.PARAMETER EstimateOnly
    Run `lms load --estimate-only` instead of loading. Safe dry run:
    reports the estimated resource usage without loading the model.

.EXAMPLE
    .\load-muse-glimmer.ps1 -EstimateOnly

.EXAMPLE
    .\load-muse-glimmer.ps1
#>
[CmdletBinding()]
param(
    [string]$ModelId,
    [switch]$EstimateOnly
)

$ErrorActionPreference = 'Stop'

# Pure, testable parser for `lms ps --json` output. Verified against
# LM Studio 0.4.3.2: the output is a JSON array of model objects, each
# with an `identifier` field, e.g.
#   [ { "identifier": "meta/muse-glimmer-1.5", "status": "idle",
#       "parallel": 1, "contextLength": 131072 } ]
# Matching is on the exact `identifier` field only. An empty array is a
# valid "nothing running" result. Malformed JSON, a non-array root, or
# an entry without a string `identifier` returns $null ("unknown");
# callers must treat $null as fail-safe, never as "not running".
function Test-ModelRunning {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ModelId,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$PsJsonOutput
    )

    if ([string]::IsNullOrWhiteSpace($PsJsonOutput)) {
        return $null
    }

    try {
        $parsed = $PsJsonOutput | ConvertFrom-Json -ErrorAction Stop
    } catch {
        return $null
    }

    if ($parsed -isnot [System.Array]) {
        return $null
    }

    foreach ($entry in $parsed) {
        if ($entry -isnot [System.Management.Automation.PSCustomObject]) {
            return $null
        }
        $identifierProperty = $entry.PSObject.Properties['identifier']
        if ($null -eq $identifierProperty -or
            $identifierProperty.Value -isnot [string]) {
            return $null
        }
        if ($identifierProperty.Value -eq $ModelId) {
            return $true
        }
    }
    return $false
}

$descriptorPath = Join-Path $PSScriptRoot 'models.json'
if (-not (Test-Path -LiteralPath $descriptorPath)) {
    Write-Error "Descriptor not found: $descriptorPath"
    exit 1
}

$descriptor = Get-Content -LiteralPath $descriptorPath -Raw | ConvertFrom-Json
if (-not $descriptor.models -or $descriptor.models.Count -eq 0) {
    Write-Error "Descriptor $descriptorPath contains no models."
    exit 1
}

if ($ModelId) {
    $model = $descriptor.models | Where-Object { $_.id -eq $ModelId } | Select-Object -First 1
    if (-not $model) {
        Write-Error "Model '$ModelId' not found in $descriptorPath"
        exit 1
    }
} else {
    $model = $descriptor.models[0]
}

if (-not $model.contextLength -or $model.contextLength -le 0) {
    Write-Error "Model '$($model.id)' has no valid contextLength in $descriptorPath"
    exit 1
}

# parallel must be a positive integer. ConvertFrom-Json yields [bool]
# for JSON booleans, so reject booleans explicitly before the numeric
# check (in PowerShell, $true -le 0 is $false, which would slip through).
if ($model.parallel -is [bool] -or
    $model.parallel -isnot [int] -and $model.parallel -isnot [long] -or
    $model.parallel -le 0) {
    Write-Error "Model '$($model.id)' has no valid parallel (positive integer) in $descriptorPath"
    exit 1
}

switch ($model.gpuOffload) {
    'max' { $gpuArg = 'max' }
    'off' { $gpuArg = 'off' }
    default {
        Write-Error "Model '$($model.id)' has unsupported gpuOffload '$($model.gpuOffload)' in $descriptorPath"
        exit 1
    }
}

if (-not (Get-Command lms -ErrorAction SilentlyContinue)) {
    Write-Error 'lms CLI not found on PATH. Install LM Studio and ensure the lms CLI is available.'
    exit 1
}

if (-not $EstimateOnly) {
    # Fail safely if the model is already running or its state cannot be
    # determined. Never unload or replace a running instance.
    $psJson = & lms ps --json 2>$null
    if ($LASTEXITCODE -ne 0) {
        Write-Error "'lms ps --json' failed with exit code $LASTEXITCODE. Refusing to load '$($model.id)'; verify with 'lms ps' first."
        exit 1
    }
    $running = Test-ModelRunning -ModelId $model.id -PsJsonOutput ($psJson -join "`n")
    if ($running -eq $true) {
        Write-Error "Model '$($model.id)' is already running. Refusing to load it again; unload it manually first if a reload is intended."
        exit 1
    }
    if ($null -eq $running) {
        Write-Error "Could not determine whether '$($model.id)' is already running (malformed or unexpected 'lms ps --json' output). Refusing to load it; verify with 'lms ps' first."
        exit 1
    }
}

$args = @('load', $model.id, '--context-length', $model.contextLength, '--gpu', $gpuArg, '--parallel', $model.parallel)
if ($EstimateOnly) {
    $args += '--estimate-only'
    Write-Host "Estimating load for $($model.id) (context $($model.contextLength), GPU $gpuArg, parallel $($model.parallel))..."
} else {
    Write-Host "Loading $($model.id) (context $($model.contextLength), GPU $gpuArg, parallel $($model.parallel))..."
}

& lms @args
if ($LASTEXITCODE -ne 0) {
    Write-Error "lms load failed with exit code $LASTEXITCODE"
    exit $LASTEXITCODE
}

if (-not $EstimateOnly) {
    Write-Host 'Verifying loaded state:'
    & lms ps
    if ($LASTEXITCODE -ne 0) {
        Write-Error "lms ps failed with exit code $LASTEXITCODE"
        exit $LASTEXITCODE
    }
}
