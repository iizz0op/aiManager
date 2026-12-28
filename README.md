# aiManager

A lightweight CLI account and session manager for AI coding agents, designed for developers and agents alike.

Each registered account gets its own command, configuration, authentication and persistent session history. The first adapter supports Codex on Windows.

## Install

Requires Windows PowerShell 5.1 or newer and Codex CLI installed on PATH.

Clone the project and install the `aim` command:

```powershell
git clone https://github.com/iizz0op/aiManager.git
cd aiManager
powershell -NoProfile -ExecutionPolicy Bypass -File .\aim.ps1 install
```

The installer writes `aim.cmd` to the npm global command directory (`%APPDATA%\npm`). If you use a different existing directory on PATH, set `AIM_BIN_DIR` in your user environment before installation so subsequent commands use the same directory. Keep the project in the same location after installation since the generated commands refer to it.

## Register a Codex account

```powershell
aim register codex codex-work
codex-work login
codex-work
codex-work resume --last
```

The registered command forwards native arguments to Codex. Use `codex-work login` to sign into the new account or `codex-work login --with-api-key` to use the native API key flow.

For a third-party Responses API-compatible endpoint:

```powershell
aim register codex codex-api --base-url https://api.example.com/v1 --model my-model --api-key-env WORK_RELAY_KEY
# Set WORK_RELAY_KEY in the environment before running the command.
codex-api
```

If `--api-key-env` is omitted, the default is `AIM_<ACCOUNT_NAME>_API_KEY` (uppercase, with hyphens replaced by underscores). API keys are never part of the registration command or registry. The account's `config.toml` is created once and can be customized in its home directory.

New custom API profiles use Codex's client-managed context compaction through the configured Responses API. If an existing profile reports `remote compaction v2 expected exactly one compaction output item`, open `.aim/homes/<account>/config.toml` and add or update this line in the existing `[model_providers.aim_custom]` section (or the provider section selected by `model_provider`), then restart Codex.

```toml
capabilities.remote_compaction = "unsupported"
```

## Query and unregister

```powershell
aim list
aim list --json
aim unregister codex-work
aim list --all --json
aim register codex codex-work
```

`list` displays registered accounts. `--all` includes accounts with retained data whose commands are no longer registered. `--json` gives agents and scripts a machine-readable array.

Unregistering removes only the account's command. Register the same name again to restore access to its configuration and history. Existing commands belonging to other software are protected against overwrite or removal.

The existing `codex` command and its default home are independent of aiManager. Account data remains local to the installation directory, including configuration, credentials stored by the agent, and conversation history.

## Architecture

- `aim.ps1`: CLI dispatch, account registry and command lifecycle.
- `adapters/Codex.psm1`: Codex-specific configuration and execution.
- `.aim/profiles/`: retained local account records.
- `.aim/homes/`: independent agent homes.

To add another coding agent, provide an adapter that creates a profile, initializes its home and runs the native CLI, then register those functions in `aim.ps1`. The registry and command lifecycle are shared.

Local account data, previous private launchers and session history are excluded from Git.

## License

[MIT](LICENSE)
