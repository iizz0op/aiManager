function New-CodexProfile {
    param([string]$Name, [string[]]$Options)

    $settings = [ordered]@{ mode = 'login'; baseUrl = $null; model = $null; apiKeyEnv = $null }
    $optionNames = @{ '--base-url' = 'baseUrl'; '--model' = 'model'; '--api-key-env' = 'apiKeyEnv' }
    for ($index = 0; $index -lt $Options.Count; $index += 2) {
        $option = $Options[$index]
        if (-not $optionNames.ContainsKey($option) -or $index + 1 -ge $Options.Count -or
            [string]::IsNullOrWhiteSpace($Options[$index + 1]) -or $Options[$index + 1].StartsWith('--')) {
            throw "Invalid Codex option '$option'. Expected --base-url, --model or --api-key-env with a value."
        }
        $key = $optionNames[$option]
        if ($null -ne $settings[$key]) { throw "Duplicate option '$option'." }
        $settings[$key] = $Options[$index + 1]
    }
    if ($settings.baseUrl) {
        $uri = $null
        if (-not [Uri]::TryCreate($settings.baseUrl, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -notin @('http', 'https') -or $uri.UserInfo -or $uri.Query -or $uri.Fragment) {
            throw 'Provide an HTTP(S) API base URL without credentials, query parameters or fragments.'
        }
        if (-not $settings.model) { throw '--model is required for a custom API endpoint.' }
        $settings.mode = 'api'
        if (-not $settings.apiKeyEnv) {
            $settings.apiKeyEnv = 'AIM_' + $Name.ToUpperInvariant().Replace('-', '_') + '_API_KEY'
        }
    } elseif ($settings.apiKeyEnv) {
        throw '--api-key-env requires --base-url.'
    }
    if ($settings.apiKeyEnv -and ($settings.apiKeyEnv -cnotmatch '^[A-Za-z_][A-Za-z0-9_]*$' -or
        $settings.apiKeyEnv -in @('CODEX_HOME', 'PATH'))) {
        throw 'Invalid API key environment variable name.'
    }
    [ordered]@{
        name = $Name
        agent = 'codex'
        home = '.aim/homes/' + $Name
        options = $settings
    }
}

function ConvertTo-TomlString([string]$Value) {
    ConvertTo-Json -InputObject $Value -Compress
}

function Initialize-CodexProfile {
    param($Profile, [string]$HomeDirectory)

    if ($Profile.options.mode -eq 'legacy') { return }
    New-Item -ItemType Directory -Path $HomeDirectory -Force | Out-Null
    $configPath = Join-Path $HomeDirectory 'config.toml'
    if (Test-Path -LiteralPath $configPath -PathType Leaf) { return }
    $options = $Profile.options
    $lines = @('cli_auth_credentials_store = "file"')
    if ($options.model) { $lines += 'model = ' + (ConvertTo-TomlString $options.model) }
    if ($options.mode -eq 'api') {
        $lines += @(
            'model_provider = "aim_custom"',
            '',
            '[model_providers.aim_custom]',
            ('name = ' + (ConvertTo-TomlString $Profile.name)),
            ('base_url = ' + (ConvertTo-TomlString $options.baseUrl)),
            'wire_api = "responses"',
            'capabilities.remote_compaction = "unsupported"',
            'requires_openai_auth = false',
            ('env_key = ' + (ConvertTo-TomlString $options.apiKeyEnv)),
            '',
            '[shell_environment_policy]',
            ('exclude = [' + (ConvertTo-TomlString $options.apiKeyEnv) + ']')
        )
    }
    $stream = [System.IO.File]::Open($configPath, 'CreateNew', 'Write', 'None')
    try {
        $bytes = [System.Text.UTF8Encoding]::new($false).GetBytes(($lines -join "`n") + "`n")
        $stream.Write($bytes, 0, $bytes.Length)
    } finally {
        $stream.Dispose()
    }
}

function Invoke-CodexProfile {
    param($Profile, [string]$HomeDirectory, [string]$ProjectRoot, [string[]]$AgentArguments)

    if ($Profile.options.mode -eq 'legacy') {
        $legacyLauncher = Join-Path $ProjectRoot 'codex-relay.legacy.ps1'
        if (-not (Test-Path -LiteralPath $legacyLauncher -PathType Leaf)) {
            $legacyLauncher = Join-Path $ProjectRoot 'codex-relay.ps1'
        }
        & $legacyLauncher @AgentArguments
        return
    }
    Initialize-CodexProfile -Profile $Profile -HomeDirectory $HomeDirectory
    $codex = Get-Command codex.cmd -ErrorAction SilentlyContinue
    if (-not $codex) { $codex = Get-Command codex.exe -ErrorAction Stop }

    $environmentChanges = @{
        CODEX_HOME                  = $HomeDirectory
        OPENAI_API_KEY              = $null
        CODEX_API_KEY               = $null
        CODEX_ACCESS_TOKEN          = $null
        OPENAI_BASE_URL             = $null
        OPENAI_FEDERATION_RULE_ID   = $null
        OPENAI_IDENTITY_TOKEN_FILE  = $null
        OPENAI_CUSTOM_SUBJECT_TOKEN = $null
        CODEX_CC_SWITCH_RELAY_KEY   = $null
    }
    if ($Profile.options.mode -eq 'api') {
        $keyName = $Profile.options.apiKeyEnv
        # The selected provider may intentionally use one of the standard key names.
        if ($environmentChanges.ContainsKey($keyName)) { $environmentChanges.Remove($keyName) }
    }
    $savedEnvironment = @{}
    try {
        foreach ($name in $environmentChanges.Keys) {
            $savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
            [Environment]::SetEnvironmentVariable($name, $environmentChanges[$name], 'Process')
        }
        & $codex.Source --no-daemon @AgentArguments
    } finally {
        foreach ($name in $savedEnvironment.Keys) {
            [Environment]::SetEnvironmentVariable($name, $savedEnvironment[$name], 'Process')
        }
    }
}

Export-ModuleMember -Function New-CodexProfile, Initialize-CodexProfile, Invoke-CodexProfile
