<#
.SYNOPSIS
Demo 0, the red: compares the resource group's inventory with the deployment record of the declared code.
.DESCRIPTION
Inventory is everything in the run's resource group, tagged or not. Expected ids come from the operations of
the run's deployment of infra/declared.bicep, an Azure record of what the code deployed. Anything else is listed
under 'Not in the deployment record:' and the exit code is 1. A missing or failed deployment record exits 1 too.
RunId comes from -RunId, out/run.json, or the one run tagged project=green-is-not-proof.
.EXAMPLE
./demos/0-tag-is-not-ownership/Invoke-OwnershipAudit.ps1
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

function Invoke-OwnershipAudit {
    <#
    .SYNOPSIS
    Prints undeclared resources and returns 1, or prints the OK line and returns 0.
    .EXAMPLE
    $code = Invoke-OwnershipAudit -OutDir ./out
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
        $rg = Get-DemoResourceGroupName -RunId $RunId
        $expected = @(Get-DeclaredResourceId -ResourceGroupName $rg -DeploymentName (Get-DemoDeploymentName -RunId $RunId))
        $inventory = @(Get-AzResource -ResourceGroupName $rg)
        $flagged = @(Find-UnownedResource -Inventory $inventory -ExpectedId $expected)
        if ($flagged.Count -gt 0) {
            Write-Host 'Not in the deployment record:'
            Write-Host ($flagged | Write-DemoOutput -SubscriptionId $sub)
            return 1
        }
        Write-Host "All $($inventory.Count) resources are in the deployment record: OK"
        return 0
    }
    catch {
        Write-Host (ConvertTo-SafeText -Text "Ownership audit failed: $($_.Exception.Message)" -SubscriptionId $sub)
        return 1
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Write-DemoToolVersion -Demo Demo0
    if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot '../../out' }
    $code = Invoke-OwnershipAudit -RunId $RunId -OutDir $OutDir
    if ($code -ne 0) { exit 1 }
}
