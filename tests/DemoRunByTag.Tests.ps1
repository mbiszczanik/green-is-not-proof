BeforeDiscovery {
    $script:Cases = @(
        @{ Name = 'Invoke-TagAudit'; ReadsRg = $false; Run = { Invoke-TagAudit -OutDir $script:out } }
        @{ Name = 'Invoke-OwnershipAudit'; ReadsRg = $true; Run = { Invoke-OwnershipAudit -OutDir $script:out } }
        @{ Name = 'Show-DiagnosticSettingLeftover'; ReadsRg = $true; Run = { Invoke-DiagnosticSettingLeftover -Step Show -OutDir $script:out } }
        @{ Name = 'Show-LiveProperty'; ReadsRg = $true; Run = { Invoke-ShowLiveProperty -OutDir $script:out } }
        @{ Name = 'New-FailedExtension'; ReadsRg = $true; Run = { Invoke-NewFailedExtension -OutDir $script:out -PollSeconds 0 } }
        @{ Name = 'Show-ExistenceVsState'; ReadsRg = $true; Run = { Invoke-ShowExistenceVsState -OutDir $script:out -ExpectFailed } }
    )
}

BeforeAll {
    $script:Sub = [guid]::NewGuid().ToString()
    $stubs = @{
        'Get-AzContext'                        = 'param()'
        'Get-AzResourceGroup'                  = '[CmdletBinding()] param($Name, $Tag)'
        'Remove-AzStorageAccount'              = 'param($ResourceGroupName, $Name, [switch]$Force)'
        'New-AzStorageAccount'                 = 'param($ResourceGroupName, $Name, $Location, $SkuName, $Kind, $Tag)'
        'Get-AzResource'                       = 'param($ResourceGroupName, $TagName, $TagValue)'
        'Get-AzResourceGroupDeployment'        = 'param($ResourceGroupName, $Name)'
        'Get-AzResourceGroupDeploymentOperation' = 'param($ResourceGroupName, $DeploymentName)'
        'Get-AzDiagnosticSetting'              = 'param($ResourceId)'
        'Get-AzOperationalInsightsWorkspace'   = 'param($ResourceGroupName, $Name)'
        'Get-AzVM'                             = '[CmdletBinding()] param($ResourceGroupName, $Name)'
        'Get-AzVMExtension'                    = 'param($ResourceGroupName, $VMName, $Name)'
        'Set-AzVMExtension'                    = 'param($ResourceGroupName, $VMName, $Location, $Name, $Publisher, $ExtensionType, $TypeHandlerVersion, $Settings)'
    }
    foreach ($n in $stubs.Keys) { Set-Item -Path "function:global:$n" -Value ([scriptblock]::Create($stubs[$n])) }
    $script:StubNames = $stubs.Keys
    $demos = "$PSScriptRoot/../demos"
    . $demos/0-tag-is-not-ownership/Invoke-TagAudit.ps1
    . $demos/0-tag-is-not-ownership/Invoke-OwnershipAudit.ps1
    . $demos/1-deleted-is-not-cleaned/Show-DiagnosticSettingLeftover.ps1 -Step Show
    . $demos/3-stub-proves-assumption/Test-WorkspaceHealth.ps1
    . $demos/3-stub-proves-assumption/Show-LiveProperty.ps1
    . $demos/5-exists-is-not-healthy/New-FailedExtension.ps1
    . $demos/5-exists-is-not-healthy/Show-ExistenceVsState.ps1

    $script:Id = '202611181805'
    $script:Rg = "rg-gnp-$($script:Id)"

    # Bodies write text with Write-Host and return the exit code last.
    function script:Invoke-Capture([scriptblock]$Block) {
        $all = @(& $Block 6>&1)
        [pscustomobject]@{ Code = $all[-1]; Text = (($all | Select-Object -SkipLast 1 | ForEach-Object { "$_" }) -join "`n") }
    }
    function script:Initialize-Mock([string[]]$TaggedRunId = @($script:Id)) {
        # An empty out dir: no run.json, so the run can only be found by its tag.
        $script:out = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $script:out
        $script:Seen = [Collections.Generic.List[string]]::new()
        $script:Groups = @($TaggedRunId | ForEach-Object { [pscustomobject]@{ Location = 'swedencentral'; Tags = @{ project = 'green-is-not-proof'; runId = $_ } } })
        $rid = "/subscriptions/$($script:Sub)/resourceGroups/$($script:Rg)/providers/Microsoft.Storage/storageAccounts/stgnp$($script:Id)"
        $res = [pscustomobject]@{ Name = "stgnp$($script:Id)"; ResourceType = 'Microsoft.Storage/storageAccounts'; Id = $rid; Tags = @{ project = 'green-is-not-proof'; runId = $script:Id } }
        $script:Res = $res
        Mock Get-AzContext { [pscustomobject]@{ Subscription = [pscustomobject]@{ Id = $script:Sub } } }
        Mock Get-DemoExpectedSubscriptionId { $script:Sub }
        Mock Get-AzResourceGroup { if ($Tag) { $script:Groups } else { $script:Seen.Add($Name); [pscustomobject]@{ Location = 'westeurope' } } }
        Mock Get-AzResource { $script:Seen.Add("$ResourceGroupName"); $script:Res }
        Mock Get-AzResourceGroupDeployment { $script:Seen.Add($ResourceGroupName); [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        Mock Get-AzResourceGroupDeploymentOperation { [pscustomobject]@{ TargetResource = $script:Res.Id } }
        Mock Get-AzDiagnosticSetting { $script:Seen.Add($ResourceId); [pscustomobject]@{ Name = 'diag-to-log' } }
        Mock Get-AzOperationalInsightsWorkspace { $script:Seen.Add($ResourceGroupName); [pscustomobject]@{ ProvisioningState = 'Succeeded' } }
        Mock Get-AzVM { $script:Seen.Add($ResourceGroupName); [pscustomobject]@{ Name = $Name; Location = 'northeurope' } }
        Mock Set-AzVMExtension { $script:Seen.Add($ResourceGroupName); throw 'VMExtensionProvisioningError: exit status 1' }
        Mock Get-AzVMExtension { $script:Seen.Add($ResourceGroupName); [pscustomobject]@{ Name = 'gnp-failing-script'; ProvisioningState = 'Failed' } }
    }
}

AfterAll { foreach ($n in $script:StubNames) { Remove-Item "function:global:$n" -ErrorAction SilentlyContinue } }

Describe 'demo scripts with no -RunId and no run.json' {
    BeforeEach { Initialize-Mock }

    It '<Name> takes the one run found by tag and works on its resource group' -ForEach $script:Cases {
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 0
        # The tag audit reads by tag; its exit 0 already means it filtered on the found run id.
        if ($ReadsRg) { ($script:Seen -join ' ') | Should -Match $script:Rg }
    }

    It 'the Recreate step takes the location from the resource group of a run found by tag' {
        Mock New-AzStorageAccount { $script:Seen.Add("$ResourceGroupName in $Location") }
        $r = Invoke-Capture { Invoke-DiagnosticSettingLeftover -Step Recreate -OutDir $script:out }
        $r.Code | Should -Be 0
        $script:Seen | Should -Contain "$($script:Rg) in westeurope"
    }

    It '<Name> exits 1 listing the run ids when several tagged runs exist, and reads nothing of either' -ForEach $script:Cases {
        Initialize-Mock @('202611181805', '202611191000')
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 1
        $r.Text | Should -Match '202611181805'
        $r.Text | Should -Match '202611191000'
        $script:Seen.Count | Should -Be 0
    }

    It '<Name> exits 1 naming the missing run.json and the tag when no tagged run exists' -ForEach $script:Cases {
        Initialize-Mock @()
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'run\.json'
        $r.Text | Should -Match 'project=green-is-not-proof'
        $script:Seen.Count | Should -Be 0
    }

    It '<Name> keeps the subscription guard for a run found by tag' -ForEach $script:Cases {
        Mock Get-DemoExpectedSubscriptionId { [guid]::NewGuid().ToString() }
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'not the demo subscription'
        $script:Seen.Count | Should -Be 0
        Should -Invoke Get-AzResourceGroup -Times 0 -Exactly
    }

    It '<Name> checks the subscription before the tag search when run.json is empty' -ForEach $script:Cases {
        Mock Get-DemoExpectedSubscriptionId { [guid]::NewGuid().ToString() }
        foreach ($content in '', "`n") {
            Set-Content -LiteralPath (Join-Path $script:out 'run.json') -Value $content -NoNewline
            $r = Invoke-Capture $Run
            $r.Code | Should -Be 1
            $r.Text | Should -Match 'not the demo subscription'
        }
        Should -Invoke Get-AzResourceGroup -Times 0 -Exactly
    }

    It '<Name> reads nothing when run.json is empty or broken and no demo subscription is configured' -ForEach $script:Cases {
        Mock Get-DemoExpectedSubscriptionId { '' }
        foreach ($content in '', '{ broken') {
            Set-Content -LiteralPath (Join-Path $script:out 'run.json') -Value $content -NoNewline
            (Invoke-Capture $Run).Code | Should -Be 1
        }
        Should -Invoke Get-AzResourceGroup -Times 0 -Exactly
        $script:Seen.Count | Should -Be 0
    }

    It '<Name> chooses nothing on an empty run.json when several or no tagged runs exist' -ForEach $script:Cases {
        foreach ($tagged in @('202611181805', '202611191000'), @()) {
            Initialize-Mock $tagged
            Set-Content -LiteralPath (Join-Path $script:out 'run.json') -Value '' -NoNewline
            (Invoke-Capture $Run).Code | Should -Be 1
            $script:Seen.Count | Should -Be 0
        }
    }

    It '<Name> accepts the subscription recorded in run.json although the configured one differs' -ForEach $script:Cases {
        Mock Get-DemoExpectedSubscriptionId { [guid]::NewGuid().ToString() }
        @{ RunId = $script:Id; SubscriptionId = $script:Sub; ResourceGroup = $script:Rg; Location = 'westeurope'; RogueVmName = 'vm-traffic' } |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $script:out 'run.json')
        (Invoke-Capture $Run).Code | Should -Be 0
    }

    It '<Name> takes the run found by tag when run.json is empty' -ForEach $script:Cases {
        Set-Content -LiteralPath (Join-Path $script:out 'run.json') -Value '' -NoNewline
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 0
        if ($ReadsRg) { ($script:Seen -join ' ') | Should -Match $script:Rg }
    }

    It '<Name> pins to the subscription recorded in run.json, not the configured one' -ForEach $script:Cases {
        @{ RunId = $script:Id; SubscriptionId = [guid]::NewGuid().ToString() } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $script:out 'run.json')
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'not the demo subscription'
        $script:Seen.Count | Should -Be 0
    }

    It '<Name> refuses when no demo subscription is configured, for a run found by tag' -ForEach $script:Cases {
        Mock Get-DemoExpectedSubscriptionId { '' }
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'not configured'
        $script:Seen.Count | Should -Be 0
        Should -Invoke Get-AzResourceGroup -Times 0 -Exactly
    }

    It 'the Delete step removes the storage account of a run found by tag' {
        Mock Remove-AzStorageAccount { $script:Seen.Add("$ResourceGroupName $Name") }
        $r = Invoke-Capture { Invoke-DiagnosticSettingLeftover -Step Delete -OutDir $script:out }
        $r.Code | Should -Be 0
        $script:Seen | Should -Contain "$($script:Rg) stgnp$($script:Id)"
    }

    It 'demo 5 puts the extension in the region of the VM of a run found by tag' {
        $null = Invoke-Capture { Invoke-NewFailedExtension -OutDir $script:out -PollSeconds 0 }
        Should -Invoke Set-AzVMExtension -Times 1 -Exactly -ParameterFilter { $Location -eq 'northeurope' }
    }

    It 'demo 5 changes nothing when the run found by tag has no VM' {
        Mock Get-AzVM { throw 'ResourceNotFound' }
        $r = Invoke-Capture { Invoke-NewFailedExtension -OutDir $script:out -PollSeconds 0 }
        $r.Code | Should -Be 1
        Should -Invoke Set-AzVMExtension -Times 0 -Exactly
    }

    It 'with -RunId and no run.json, nothing is created: <Name>' -ForEach @(
        @{ Name = 'Recreate'; Run = { Invoke-DiagnosticSettingLeftover -Step Recreate -RunId $script:Id -OutDir $script:out } }
        @{ Name = 'New-FailedExtension'; Run = { Invoke-NewFailedExtension -RunId $script:Id -OutDir $script:out -PollSeconds 0 } }
    ) {
        Mock New-AzStorageAccount { }
        $r = Invoke-Capture $Run
        $r.Code | Should -Be 1
        $r.Text | Should -Match 'run\.json'
        Should -Invoke New-AzStorageAccount -Times 0 -Exactly
        Should -Invoke Set-AzVMExtension -Times 0 -Exactly
    }
}
