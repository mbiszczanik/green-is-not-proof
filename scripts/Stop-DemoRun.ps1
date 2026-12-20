<#
.SYNOPSIS
Tears down one demo run and reports exactly what it checked afterwards.
.DESCRIPTION
Removes diagnostic settings on every resource in the run's group (and on the four storage sub-services), lists
them again and stops with exit 1 if any are still listed (the remove call's success is not trusted). A diagnostic
setting is a separate resource that deleting the group may not cascade to. Then deletes the group, checks that it
is gone and queries resources tagged runId=<id> (up to 6 times, 10 s apart), exiting 1 if any remain. Not covered:
untagged resources outside the group, such as the shared NetworkWatcherRG. The run id comes from -RunId
or out/run.json, else the one run tagged project=green-is-not-proof in the current subscription; run.json and the generated SSH key pair are removed only after a clean teardown, and only when run.json is
this run's (another run's record keeps its keys, and so does an empty run.json, which is kept for manual removal). The current subscription must
equal the one in run.json (or the configured demo subscription when there is no run.json for the run: a run found by -RunId or by tag). If the run's storage
account is missing from the group (demo 1 deleted it), it recreates the account empty first, because a diagnostic setting
it left behind can only be listed and removed through the account.
.EXAMPLE
./scripts/Stop-DemoRun.ps1 -RunId 202611181805
#>
[CmdletBinding()]
param(
    [string]$RunId,
    [string]$OutDir
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. $PSScriptRoot/../lib/RunContext.ps1
. $PSScriptRoot/../lib/Mask.ps1
. $PSScriptRoot/../lib/DiagnosticSettings.ps1

function Invoke-StopDemoRun {
    <#
    .SYNOPSIS
    Runs the teardown and returns 0 on success or 1 on any failure or leftover resource.
    .EXAMPLE
    $code = Invoke-StopDemoRun -RunId '202611181805' -OutDir ./out
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [string]$RunId,
        [Parameter(Mandatory)][string]$OutDir,
        [int]$PollDelaySeconds = 10
    )
    $sub = ''
    try {
        $ctx = Get-AzContext
        if (-not $ctx) { Write-Host 'Run Connect-AzAccount first'; return 1 }
        $sub = $ctx.Subscription.Id

        $runFile = Join-Path $OutDir 'run.json'
        # The tag search reads Azure, so the guard goes first.
        if (-not $RunId -and -not (Read-DemoRun -OutDir $OutDir)) { Assert-DemoRunSubscription -Run $null -Current $sub }
        $RunId = Resolve-DemoRunId -OutDir $OutDir -RunId $RunId
        if ($RunId -notmatch '^\d{12}$') { throw "RunId must be 12 digits (yyyyMMddHHmm), got '$RunId'" }
        $rg = Get-DemoResourceGroupName -RunId $RunId
        $run = Read-DemoRun -OutDir $OutDir -RunId $RunId
        Assert-DemoRunSubscription -Run $run -Current $sub

        if (Test-DemoResourceGroup -Name $rg) {
            $inventory = @(Get-AzResource -ResourceGroupName $rg)
            $storageName = if ($run -and $run.PSObject.Properties['StorageAccountName'] -and $run.StorageAccountName) { [string]$run.StorageAccountName } else { "stgnp$RunId" }
            $present = @($inventory | Where-Object { $_.PSObject.Properties['ResourceType'] -and $_.PSObject.Properties['Name'] -and $_.ResourceType -eq 'Microsoft.Storage/storageAccounts' } | ForEach-Object { [string]$_.Name })
            if ($storageName -notin $present) {
                # A diagnostic setting outlives its deleted account and cannot be listed while the parent is gone (live 2026-11-04),
                # so recreate the account empty, let the sweep below find the setting again, then delete the group.
                Write-Host "Storage $storageName from this run is missing; recreating it empty so a diagnostic setting it left behind can be listed and removed."
                $location = [string](Get-AzResourceGroup -Name $rg).Location
                $tag = Get-DemoTag -RunId $RunId
                $maxRetries = 12
                for ($i = 0; ; $i++) {
                    try {
                        $created = New-AzStorageAccount -ResourceGroupName $rg -Name $storageName -Location $location -SkuName Standard_LRS -Kind StorageV2 -Tag $tag -ErrorAction Stop
                        break
                    }
                    catch {
                        if ($_.Exception.Message -notmatch 'StorageAccountAlreadyTaken|AlreadyExists|already taken') { throw }
                        if ($i -ge $maxRetries) { throw "name $storageName still held by Azure after $($maxRetries * $PollDelaySeconds) s, run the teardown again shortly" }
                        if ($PollDelaySeconds -gt 0) { Start-Sleep -Seconds $PollDelaySeconds }
                    }
                }
                $inventory = @(Get-AzResource -ResourceGroupName $rg)
                # The listing can lag behind the create (seen live), so name the new account from the create result.
                if ($storageName -notin @($inventory | Where-Object { $_.PSObject.Properties['Name'] } | ForEach-Object { [string]$_.Name })) {
                    $inventory += [pscustomobject]@{ Name = $storageName; ResourceType = 'Microsoft.Storage/storageAccounts'; ResourceId = [string]$created.Id }
                }
            }
            $removed = 0
            $ids = foreach ($res in $inventory) {
                $res.ResourceId
                if ($res.ResourceType -eq 'Microsoft.Storage/storageAccounts') {
                    'blob', 'file', 'queue', 'table' | ForEach-Object { "$($res.ResourceId)/${_}Services/default" }
                }
            }
            foreach ($id in $ids) { $removed += Remove-DemoDiagnosticSetting -ResourceId $id -SubscriptionId $sub }
            Write-Host "Removed $removed diagnostic setting(s)"
            # Read back: a remove call that returns is a declaration, the listing afterwards is the evidence.
            $still = @(foreach ($id in $ids) { Get-DemoDiagnosticSettingName -ResourceId $id | ForEach-Object { "$id -> $_" } })
            if ($still.Count -gt 0) {
                Write-Host 'Diagnostic settings still listed after removal; the resource group was not deleted:'
                Write-Host (ConvertTo-SafeText -Text ($still -join "`n") -SubscriptionId $sub)
                return 1
            }
            Write-Host "Listed again: no diagnostic settings remain on $(@($ids).Count) resource(s) and sub-service(s)"
            $deleted = Remove-AzResourceGroup -Name $rg -Force
            if ($deleted -is [bool] -and -not $deleted) { throw "Remove-AzResourceGroup returned false for $rg" }
            Write-Host "Deleted resource group $rg"
        }
        else {
            Write-Host "Resource group $rg not found, skipping deletion"
        }

        if (Test-DemoResourceGroup -Name $rg) { Write-Host "Resource group $rg still exists"; return 1 }
        # Tag queries lag behind a delete, so poll before calling anything a leftover.
        for ($i = 1; $i -le 6; $i++) {
            $left = @(Get-AzResource -TagName runId -TagValue $RunId)
            if ($left.Count -eq 0) { break }
            if ($i -lt 6 -and $PollDelaySeconds -gt 0) { Start-Sleep -Seconds $PollDelaySeconds }
        }
        if ($left.Count -gt 0) {
            Write-Host "Resources tagged runId=$RunId still exist:"
            Write-Host (($left | Select-Object ResourceId, Name | Write-DemoOutput -SubscriptionId $sub))
            return 1
        }
        Write-Host "Resource group $rg gone; no resources tagged runId=$RunId in the subscription. Not covered: untagged resources outside the group."

        $keepKeys = $false
        if (Test-Path $runFile) {
            $rec = Read-DemoRun -OutDir $OutDir
            # The key pair belongs to the run that wrote run.json; another run's record keeps its keys.
            if ($rec -and $rec.RunId -ne $RunId) {
                $keepKeys = $true
                Write-Host 'run.json belongs to another run; kept it and the SSH key pair in out/'
            }
            elseif (-not $rec) {
                # An empty record does not say whose keys these are; the file stays so that a re-run keeps them too.
                $keepKeys = $true
                Write-Host 'run.json is empty; kept it and any SSH key pair in out/. Check whether the keys are still needed, then remove out/run.json by hand.'
            }
            else { Remove-Item $runFile -Force }
        }
        # The VM it opened is gone; a key left in out/ is a credential with nothing to protect.
        foreach ($k in 'demo_key', 'demo_key.pub') {
            if ($keepKeys) { break }
            $kp = Join-Path $OutDir $k
            if (Test-Path -LiteralPath $kp) { Remove-Item -LiteralPath $kp -Force; Write-Host "Deleted out/$k" }
        }
        return 0
    }
    catch {
        Write-Host (ConvertTo-SafeText -Text "Stop-DemoRun failed: $($_.Exception.Message)" -SubscriptionId $sub)
        return 1
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not $OutDir) { $OutDir = Join-Path $PSScriptRoot '../out' }
    $code = Invoke-StopDemoRun -RunId $RunId -OutDir $OutDir
    if ($code -ne 0) { exit 1 }
}
