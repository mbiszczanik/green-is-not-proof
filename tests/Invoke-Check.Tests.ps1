BeforeAll {
    $script:Pwsh = (Get-Process -Id $PID).Path
    $script:Repo = Split-Path -Parent $PSScriptRoot

    # Each fixture is a copy of the real entry point whose public-content step is a stub, run in a child process.
    function script:Invoke-Fixture {
        param([string]$Name, [string]$Stub, [string]$AnalyzerVersion)
        $dir = Join-Path $TestDrive $Name
        $null = New-Item -ItemType Directory -Path (Join-Path $dir 'tools')
        Copy-Item -LiteralPath (Join-Path $script:Repo 'tools/Invoke-Check.ps1') -Destination (Join-Path $dir 'tools')
        Copy-Item -LiteralPath (Join-Path $script:Repo 'PSScriptAnalyzerSettings.psd1') -Destination $dir
        Set-Content -LiteralPath (Join-Path $dir 'tools/Test-PublicContent.ps1') -Value $Stub
        if ($AnalyzerVersion) {
            $entry = Join-Path $dir 'tools/Invoke-Check.ps1'
            (Get-Content -LiteralPath $entry -Raw).Replace('1.25.0', $AnalyzerVersion) | Set-Content -LiteralPath $entry
        }
        $out = & $script:Pwsh -NoProfile -File (Join-Path $dir 'tools/Invoke-Check.ps1') -Lane Fast 2>&1 | Out-String
        [pscustomobject]@{ Code = $LASTEXITCODE; Output = $out }
    }
}

Describe 'Invoke-Check' {
    It 'fails a step that writes output and exits non-zero, names it and shows the output' {
        $r = Invoke-Fixture 'exit' "'step output'; exit 1"
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'step output'
        $r.Output | Should -Match 'FAILED: Public content'
    }
    It 'fails a step that writes output and throws' {
        $r = Invoke-Fixture 'throw' "'step output'; throw 'boom'"
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'step output'
        $r.Output | Should -Match 'FAILED: Public content'
    }
    It 'fails when the pinned analyzer is missing, and still runs the later step' {
        $r = Invoke-Fixture 'analyzer' "'later step ran'; exit 0" -AnalyzerVersion '0.0.1'
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'later step ran'
        $r.Output | Should -Match 'FAILED: PSScriptAnalyzer'
    }
    It 'passes a step that writes output and exits zero' {
        $r = Invoke-Fixture 'pass' "'step output'; exit 0"
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'step output'
        $r.Output | Should -Match 'OK: Fast lane passed'
    }
}
