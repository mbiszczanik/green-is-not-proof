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

    # A fake tool in its own PATH folder: prints a version banner and exits $VersionExit; every other call exits 0.
    function script:New-FakeTool {
        param([string]$Dir, [string]$Name, [string]$Flag, [string]$Banner, [int]$VersionExit)
        if ($IsWindows) {
            Set-Content -LiteralPath (Join-Path $Dir "$Name.cmd") -Value "@echo off`r`nif `"%1`"==`"$Flag`" (echo $Banner& exit /b $VersionExit)`r`nexit /b 0"
        }
        else {
            $file = Join-Path $Dir $Name
            Set-Content -LiteralPath $file -Value "#!/bin/sh`nif [ `"`$1`" = '$Flag' ]; then echo '$Banner'; exit $VersionExit; fi`nexit 0" -NoNewline
            & chmod +x $file
        }
    }

    function script:Invoke-FullFixture {
        param([string]$Name, [int]$BicepVersionExit)
        $dir = Join-Path $TestDrive $Name
        $bin = Join-Path $dir 'bin'
        $null = New-Item -ItemType Directory -Path (Join-Path $dir 'tools'), $bin
        Copy-Item -LiteralPath (Join-Path $script:Repo 'tools/Invoke-Check.ps1') -Destination (Join-Path $dir 'tools')
        Copy-Item -LiteralPath (Join-Path $script:Repo 'PSScriptAnalyzerSettings.psd1') -Destination $dir
        foreach ($stub in 'Invoke-CiPester.ps1', 'Test-PublicContent.ps1') { Set-Content -LiteralPath (Join-Path $dir "tools/$stub") -Value 'exit 0' }
        New-FakeTool $bin 'bicep' '--version' 'Bicep CLI version 0.38.5' $BicepVersionExit
        # markdownlint-cli2 --help exits 2 by design, so its banner is the only evidence of the version.
        New-FakeTool $bin 'markdownlint-cli2' '--help' 'markdownlint-cli2 v0.24.0 fake' 2
        $path = $env:PATH
        try {
            $env:PATH = $bin + [IO.Path]::PathSeparator + $path
            $out = & $script:Pwsh -NoProfile -File (Join-Path $dir 'tools/Invoke-Check.ps1') -Lane Full 2>&1 | Out-String
            [pscustomobject]@{ Code = $LASTEXITCODE; Output = $out }
        }
        finally { $env:PATH = $path }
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
    It 'fails the Bicep step when the version probe exits non-zero although the banner and the lint pass' {
        $r = Invoke-FullFixture 'probe-bad' -BicepVersionExit 1
        $r.Code | Should -Be 1
        $r.Output | Should -Match 'FAILED: Bicep lint'
    }
    It 'passes the full lane with the pinned tools' {
        $r = Invoke-FullFixture 'probe-good' -BicepVersionExit 0
        $r.Code | Should -Be 0 -Because $r.Output
        $r.Output | Should -Match 'OK: Full lane passed'
    }
    It 'passes a step that writes output and exits zero' {
        $r = Invoke-Fixture 'pass' "'step output'; exit 0"
        $r.Code | Should -Be 0
        $r.Output | Should -Match 'step output'
        $r.Output | Should -Match 'OK: Fast lane passed'
    }
}
