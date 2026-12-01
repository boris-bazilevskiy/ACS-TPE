#requires -Version 7.2
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InputPath,
    [string]$SchemaPath = (Join-Path $PSScriptRoot 'schema/tpe-provisioning-input.schema.json')
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if (-not (Test-Path $InputPath)) { throw "Input file not found: $InputPath" }
if (-not (Test-Path $SchemaPath)) { throw "Schema file not found: $SchemaPath" }
$json = Get-Content $InputPath -Raw
$null = $json | ConvertFrom-Json
if (Get-Command Test-Json -ErrorAction SilentlyContinue) {
    if (-not (Test-Json -Json $json -SchemaFile $SchemaPath)) { throw 'Input failed JSON Schema validation.' }
} else {
    Write-Warning 'Test-Json is unavailable. Only JSON parsing was validated.'
}
Write-Host 'TPE provisioning input is valid.' -ForegroundColor Green
