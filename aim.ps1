$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$stateRoot = Join-Path $root '.aim'
$profileDir = Join-Path $stateRoot 'profiles'
$utf8 = [System.Text.UTF8Encoding]::new($false)

Import-Module (Join-Path $root 'adapters/Codex.psm1') -ErrorAction Stop
$adapters = @{
    codex = @{
        create = 'New-CodexProfile'
        initialize = 'Initialize-CodexProfile'
        run = 'Invoke-CodexProfile'
    }
}

function Show-Usage {
    @'
aiManager - coding agent account manager

  aim register codex <name> [--base-url URL --model MODEL --api-key-env VAR]
  aim unregister <name>
  aim list [--all] [--json]

After registration, use <name> login, <name> resume, or any native agent command.
Unregistering removes the command; the account configuration and history are kept.
Install aim with .\aim.ps1 install.
'@
}

function Assert-Name([string]$Name) {
    if ($Name -cnotmatch '^[a-z][a-z0-9-]{0,63}$' -or
        $Name -match '^(aim|con|prn|aux|nul|com[1-9]|lpt[1-9])$') {
        throw 'Use a non-reserved command name with 1-64 lowercase letters, digits, or hyphens.'
    }
}

function Get-BinDirectory {
    if ($env:AIM_BIN_DIR) {
        $directory = $env:AIM_BIN_DIR
    } else {
        $directory = Join-Path $env:APPDATA 'npm'
    }
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        throw 'Set AIM_BIN_DIR to an existing directory on your PATH (for example, the npm global bin directory).'
    }
    (Resolve-Path -LiteralPath $directory).ProviderPath
}

function Write-NewFile([string]$Path, [string]$Content) {
    $stream = [System.IO.File]::Open($Path, 'CreateNew', 'Write', 'None')
    try {
        $bytes = $utf8.GetBytes($Content)
        $stream.Write($bytes, 0, $bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function Get-ProfilePath([string]$Name) {
    Join-Path $profileDir ($Name + '.json')
}

function Read-Profile([string]$Name) {
    $path = Get-ProfilePath $Name
    if (Test-Path -LiteralPath $path -PathType Leaf) {
        Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    }
}

function Save-Profile($Profile) {
    Write-NewFile (Get-ProfilePath $Profile.name) ($Profile | ConvertTo-Json -Depth 8)
}

function Get-ShimText([string]$Name) {
    $entry = (Join-Path $root 'aim.ps1').Replace('%', '%%')
    $arguments = if ($Name -eq 'aim') { '%*' } else { 'run "' + $Name + '" %*' }
    "@echo off`r`nsetlocal DisableDelayedExpansion`r`npowershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$entry`" $arguments`r`nexit /b %errorlevel%`r`n"
}

function Get-LegacyShimText {
    $entry = Join-Path $root 'codex-relay.ps1'
    "@echo off`r`npowershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$entry`" %*`r`nexit /b %errorlevel%`r`n"
}

function Get-ShimStatus([string]$Name, [string]$Bin, $Profile) {
    $path = Join-Path $Bin ($Name + '.cmd')
    if (-not (Test-Path -LiteralPath $path)) { return 'unregistered' }
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return 'conflict' }
    $content = (Get-Content -LiteralPath $path -Raw).Trim()
    $normalized = $content -replace '\r\n', "`n"
    if ($normalized -ceq ((Get-ShimText $Name).Trim() -replace '\r\n', "`n")) {
        return 'registered'
    }
    if ($Profile -and $Profile.options.mode -eq 'legacy' -and $Name -eq 'codex-relay' -and
        $normalized -ieq ((Get-LegacyShimText).Trim() -replace '\r\n', "`n")) {
        return 'registered'
    }
    'conflict'
}

function Assert-ShimAvailable([string]$Name, [string]$Bin, $Profile) {
    $path = Join-Path $Bin ($Name + '.cmd')
    if (Test-Path -LiteralPath $path) { throw "Command file already exists: $path" }
    foreach ($command in (Get-Command -Name $Name -All -ErrorAction SilentlyContinue)) {
        if ($command.CommandType -eq 'ExternalScript') {
            if ($Name -eq 'aim' -and $command.Source -eq (Join-Path $root 'aim.ps1')) { continue }
            if ($Profile -and $Profile.options.mode -eq 'legacy' -and
                $command.Source -eq (Join-Path $root 'codex-relay.ps1')) { continue }
        }
        throw "Command '$Name' already exists on PATH. Choose another name."
    }
}

function Import-LegacyProfile {
    $legacyHome = Join-Path $root '.codex-relay/home'
    $legacyLauncher = Join-Path $root 'codex-relay.ps1'
    $privateLauncher = Join-Path $root 'codex-relay.legacy.ps1'
    if ((Test-Path -LiteralPath $legacyHome -PathType Container) -and
        ((Test-Path -LiteralPath $legacyLauncher -PathType Leaf) -or
         (Test-Path -LiteralPath $privateLauncher -PathType Leaf)) -and
        -not (Read-Profile 'codex-relay')) {
        Save-Profile ([ordered]@{
            name = 'codex-relay'
            agent = 'codex'
            home = '.codex-relay/home'
            options = @{ mode = 'legacy' }
        })
    }
}

function Convert-LegacyRegistration([string]$Bin) {
    $profile = Read-Profile 'codex-relay'
    if (-not $profile -or $profile.options.mode -ne 'legacy') { return }
    if ((Get-ShimStatus 'codex-relay' $Bin $profile) -ne 'registered') { return }

    $path = Join-Path $Bin 'codex-relay.cmd'
    $content = (Get-Content -LiteralPath $path -Raw).Trim() -replace '\r\n', "`n"
    if ($content -ieq ((Get-LegacyShimText).Trim() -replace '\r\n', "`n")) {
        $temporary = Join-Path $Bin ('.aim-' + [Guid]::NewGuid().ToString('N') + '.tmp')
        $backup = $temporary + '.bak'
        $replaced = $false
        try {
            Write-NewFile $temporary (Get-ShimText 'codex-relay')
            [System.IO.File]::Replace($temporary, $path, $backup)
            $replaced = $true
        } finally {
            if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
            if ($replaced -and (Test-Path -LiteralPath $backup)) { Remove-Item -LiteralPath $backup }
        }
    }

    # A private filename avoids shadowing the registered global command when '.' is on PATH.
    $legacyLauncher = Join-Path $root 'codex-relay.ps1'
    $privateLauncher = Join-Path $root 'codex-relay.legacy.ps1'
    if ((Test-Path -LiteralPath $legacyLauncher -PathType Leaf) -and
        -not (Test-Path -LiteralPath $privateLauncher)) {
        Move-Item -LiteralPath $legacyLauncher -Destination $privateLauncher
    }
}

function Register-Account([string]$Agent, [string]$Name, [string[]]$Options, [string]$Bin) {
    Assert-Name $Name
    if (-not $adapters.ContainsKey($Agent)) { throw "Unsupported agent '$Agent'. Available: $($adapters.Keys -join ', ')" }
    $adapter = $adapters[$Agent]
    $profile = Read-Profile $Name
    if ($profile) {
        if ($profile.agent -ne $Agent) { throw "Account '$Name' belongs to agent '$($profile.agent)'." }
        if ($Options.Count -gt 0) {
            $requested = & $adapter.create -Name $Name -Options $Options
            foreach ($key in $requested.options.Keys) {
                if ($requested.options[$key] -ne $profile.options.$key) {
                    throw "Account '$Name' already has a saved configuration. Register it again without options to restore it."
                }
            }
        }
    }
    $status = Get-ShimStatus $Name $Bin $profile
    if ($status -eq 'conflict') { throw "Command '$Name' is owned by another program." }
    if ($status -eq 'registered' -and -not $profile) { throw "Command '$Name' exists without an account record." }
    if ($status -eq 'unregistered') { Assert-ShimAvailable $Name $Bin $profile }
    if (-not $profile) {
        $profile = & $adapter.create -Name $Name -Options $Options
        Save-Profile $profile
    }
    & $adapter.initialize -Profile $profile -HomeDirectory (Join-Path $root $profile.home)
    if ($status -eq 'unregistered') {
        Write-NewFile (Join-Path $Bin ($Name + '.cmd')) (Get-ShimText $Name)
    }
    if ($profile.options.mode -eq 'legacy') { Convert-LegacyRegistration $Bin }
    "Registered $Name ($Agent)"
}

function Unregister-Account([string]$Name, [string]$Bin) {
    Assert-Name $Name
    $profile = Read-Profile $Name
    if (-not $profile) { throw "Unknown account '$Name'." }
    $status = Get-ShimStatus $Name $Bin $profile
    if ($status -eq 'conflict') { throw "Command '$Name' is owned by another program." }
    if ($status -eq 'registered') {
        if ($profile.options.mode -eq 'legacy') { Convert-LegacyRegistration $Bin }
        Remove-Item -LiteralPath (Join-Path $Bin ($Name + '.cmd'))
    }
    "Unregistered $Name. Account data kept at $($profile.home)."
}

function Get-Accounts([string]$Bin, [bool]$All) {
    foreach ($file in (Get-ChildItem -LiteralPath $profileDir -Filter '*.json' -File | Sort-Object Name)) {
        $profile = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        $status = Get-ShimStatus $profile.name $Bin $profile
        if ($All -or $status -ne 'unregistered') {
            [pscustomobject][ordered]@{
                name = $profile.name
                agent = $profile.agent
                auth = $profile.options.mode
                status = $status
                home = Join-Path $root $profile.home
            }
        }
    }
}

try {
    if ($args.Count -eq 0 -or $args[0] -in @('help', '--help', '-h')) { Show-Usage; exit 0 }
    $action = $args[0]
    $remaining = @($args | Select-Object -Skip 1)

    if ($action -eq 'run') {
        if ($remaining.Count -lt 1) { throw 'Missing account name.' }
        Assert-Name $remaining[0]
        $profile = Read-Profile $remaining[0]
        if (-not $profile) { throw "Unknown account '$($remaining[0])'." }
        if (-not $adapters.ContainsKey($profile.agent)) { throw "Unsupported agent '$($profile.agent)'." }
        $adapter = $adapters[$profile.agent]
        $arguments = @($remaining | Select-Object -Skip 1)
        & $adapter.run -Profile $profile -HomeDirectory (Join-Path $root $profile.home) -ProjectRoot $root -AgentArguments $arguments
        exit $LASTEXITCODE
    }

    if ($action -notin @('install', 'register', 'unregister', 'list')) { throw "Unknown command '$action'. Run aim --help." }
    $bin = Get-BinDirectory
    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
    $lock = [System.IO.File]::Open((Join-Path $stateRoot 'manager.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        Import-LegacyProfile
        switch ($action) {
            'install' {
                if ($remaining.Count -ne 0) { throw 'Usage: aim install' }
                if ((Get-ShimStatus 'aim' $bin $null) -ne 'registered') {
                    Assert-ShimAvailable 'aim' $bin
                    Write-NewFile (Join-Path $bin 'aim.cmd') (Get-ShimText 'aim')
                }
                Convert-LegacyRegistration $bin
                "Installed aim at $(Join-Path $bin 'aim.cmd')"
            }
            'register' {
                if ($remaining.Count -lt 2) { throw 'Usage: aim register <agent> <name> [options]' }
                Register-Account $remaining[0] $remaining[1] @($remaining | Select-Object -Skip 2) $bin
            }
            'unregister' {
                if ($remaining.Count -ne 1) { throw 'Usage: aim unregister <name>' }
                Unregister-Account $remaining[0] $bin
            }
            'list' {
                foreach ($option in $remaining) {
                    if ($option -cnotin @('--all', '--json')) { throw "Unknown list option '$option'." }
                }
                $accounts = @(Get-Accounts $bin ($remaining -contains '--all'))
                if ($remaining -contains '--json') {
                    ConvertTo-Json -InputObject $accounts -Depth 5
                } elseif ($accounts.Count -eq 0) {
                    'No registered accounts.'
                } else {
                    $accounts | Format-Table name, agent, auth, status, home -AutoSize
                }
            }
        }
    } finally {
        $lock.Dispose()
    }
    exit 0
} catch {
    [Console]::Error.WriteLine("aim: $($_.Exception.Message)")
    exit 1
}
