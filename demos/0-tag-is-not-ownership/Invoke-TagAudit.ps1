<#
.SYNOPSIS
Demo 0, the green: lists resources carrying the project tags and reports OK.
.DESCRIPTION
Looks only at tags, never at the deployment record. The rogue VM carries the tags, so the audit passes.
RunId comes from -RunId, out/run.json, or the one run tagged project=green-is-not-proof.
.EXAMPLE
./demos/0-tag-is-not-ownership/Invoke-TagAudit.ps1
#>
[CmdletBinding()]
param(
    [string]$RunId,
    [string]$OutDir
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. $PSScriptRoot/../../lib/RunContext.ps1
. $PSScriptRoot/../../lib/Mask.ps1
. $PSScriptRoot/../../lib/Ownership.ps1
. $PSScriptRoot/../../lib/ToolVersion.ps1

function Invoke-TagAudit {
    <#
    .SYNOPSIS
    Prints the tagged resources and the OK line; returns 0, or 1 on any failure.
    .EXAMPLE
    $code = Invoke-TagAudit -OutDir ./out
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param([string]$RunId, [Parameter(Mandatory)][string]$OutDir)
    $sub = ''
    try {
        $ctx = Get-AzContext
        if (-not $ctx) { Write-Host 'Run Connect-AzAccount first'; return 1 }
        $sub = $ctx.Subscription.Id
        $byTag = -not $RunId -and -not (Test-Path -LiteralPath (Join-Path $OutDir 'run.json'))
        # The tag search reads Azure, so the guard goes first.
        if ($byTag) { Assert-DemoRunSubscription -Run $null -Current $sub }
        try { $RunId = Resolve-DemoRunId -RunId $RunId -OutDir $OutDir }
        catch {
            if ($_.Exception.Message -ne 'No -RunId given and no run.json found') { throw }
            throw "No -RunId given and no run.json found; no resource group tagged project=green-is-not-proof in the current subscription either. Pass -RunId."
        }
        Assert-DemoRunSubscription -Run (Read-DemoRun -OutDir $OutDir -RunId $RunId) -Current $sub
        $found = @(Get-AzResource -TagName 'project' -TagValue 'green-is-not-proof' |
                Where-Object { $_.Tags -and $_.Tags['runId'] -eq $RunId })
        if ($found.Count -eq 0) { throw 'Empty inventory' }
        $table = $found | Select-Object Name, ResourceType | Write-DemoOutput -SubscriptionId $sub
        Write-Host $table
        Write-Host ''
        Write-Host "All $($found.Count) resources carry project tags: OK"
        return 0
    }
    catch {
        Write-Host (ConvertTo-SafeText -Text "Tag audit failed: $($_.Exception.Message)" -SubscriptionId $sub)
        return 1
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Write-DemoToolVersion -Demo Demo0
    if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot '../../out' }
    $code = Invoke-TagAudit -RunId $RunId -OutDir $OutDir
    if ($code -ne 0) { exit 1 }
}
