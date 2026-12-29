# Runner Desk

<img src="https://tsra0ne.github.io/RunnerDesk/assets/runner-desk.png" width="92" height="92" alt="Runner Desk icon">

Runner Desk is a SwiftUI app for setting up and monitoring self-hosted GitHub Actions runners on a Mac. It supports repository and organization runners on GitHub.com, with separate status for the local service and GitHub’s job queue.

[Download site](https://tsra0ne.github.io/RunnerDesk/) · [GitHub Releases](https://github.com/tsra0ne/RunnerDesk/releases) · [MIT license](LICENSE)

## Requirements

- macOS 14 Sonoma or later on Apple Silicon or Intel.
- GitHub CLI signed in to GitHub.com. Registering and monitoring a runner requires admin access to the repository or organization.
- Xcode 16 or later for the Homebrew source install and development. Open Xcode once to complete its setup.
- macOS administrator approval to enable a boot-time service.

## Install with Homebrew

The cask installs the notarized universal app and GitHub CLI using Homebrew with Apple’s Command Line Tools.

```sh
brew tap tsra0ne/runnerdesk https://github.com/tsra0ne/RunnerDesk.git
brew install --cask tsra0ne/runnerdesk/runner-desk
```

Open **Runner Desk** from Applications. To update, run `brew update` and `brew upgrade --cask runner-desk`.

You can also download the [notarized universal app ZIP](https://github.com/tsra0ne/RunnerDesk/releases/latest/download/RunnerDesk-macos-universal.zip), unzip it, and move **RunnerDesk.app** to Applications. Install GitHub CLI separately if you use the ZIP.

### Build with the Homebrew formula

The source formula builds the universal app using Xcode 16 or later and installs GitHub CLI.

```sh
brew tap tsra0ne/runnerdesk https://github.com/tsra0ne/RunnerDesk.git
brew install --formula tsra0ne/runnerdesk/runner-desk
runner-desk
```

To update the formula, run `brew update` and `brew upgrade --formula runner-desk`. You can also download the [versioned source archive](https://github.com/tsra0ne/RunnerDesk/releases/latest/download/RunnerDesk-source.tar.gz).

## Build from source and sign in

1. On macOS 14 or later, open `RunnerDesk.xcodeproj` in Xcode 16 or later. Select the **RunnerDesk** scheme and **My Mac**, then choose **Product → Run**. The project uses local signing and has no third-party Swift dependencies.
2. If GitHub CLI is missing, install it with Homebrew. Sign in from Terminal before setting up a runner.

   ```sh
   brew install gh
   gh auth login --hostname github.com
   gh auth status --hostname github.com
   ```

3. For a repository runner, the signed-in account needs repository admin access and the CLI’s `repo` scope for private repository access. For an organization runner, it needs organization admin access and the `admin:org` scope. If needed, run `gh auth refresh --hostname github.com --scopes admin:org` and authorize the CLI for your organization’s SSO. Organization policy must allow the runner and the repositories that use its runner group. [GitHub’s self-hosted runner API permissions](https://docs.github.com/en/rest/actions/self-hosted-runners)

In Runner Desk, use **Check GitHub CLI Sign-In** to check whether the app can reach GitHub with your saved CLI account. The app looks for `gh` on the inherited path and in the standard Homebrew locations for Apple Silicon and Intel.

## Set up a runner

1. Click **Add Runner**. Select **Repository** and enter `owner/repo`, or select **Organization** and enter the GitHub organization login.
2. Enter a unique name such as `mac-mini-test` and add a custom label such as `mac-local-test`. GitHub also assigns `self-hosted`, the platform, and the architecture.
3. Choose a parent folder or use the default under `~/Library/Application Support/Runner Desk/Runners`. Runner Desk makes a dedicated subfolder. The runner package is stored in its `runner/` directory, with workflow files in `runner/_work/`.
4. Choose **Start runner** to set when macOS starts the runner. You can also change **Startup** in the configuration of an existing Runner Desk runner.
5. Click **Set Up Runner**. Runner Desk verifies the official package against GitHub’s published SHA-256 digest, registers it using a short-lived token, and starts the service. The dashboard can show **Running** locally before GitHub shows **Idle**. [GitHub’s guide to adding self-hosted runners](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners)

Use runners only for trusted workloads. Workflow steps execute with the macOS runner account’s permissions. A private test repository and a dedicated macOS account are suitable for the smoke test. Runner Desk keeps registration tokens in memory and displays GitHub runner lifecycle events without raw diagnostic messages.

## Start runners automatically

| Startup mode | When it runs |
| --- | --- |
| **While Runner Desk is open** | This session’s runner. Quitting the app prompts you to stop it. After a force quit, it can remain loaded until logout or until you reopen Runner Desk and stop it. |
| **At macOS sign-in** | The default. A user LaunchAgent starts at sign-in and can continue after Runner Desk quits. |
| **At Mac startup** | A system LaunchDaemon starts the runner before desktop sign-in and keeps it running under the macOS user who owns the runner. macOS prompts for administrator approval when installing or changing this service. |

For boot-time startup, use a local folder the runner account can access before sign-in. If FileVault requires a preboot unlock, unlock the Mac so macOS can finish booting. Jobs that need an unlocked keychain or a graphical session are better suited to the sign-in mode. [Apple’s startup and login lifecycle](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/Lifecycle.html)

**Stop** disables automatic startup until you choose **Start** again. Stopping or removing a boot-time service requires administrator approval. To verify boot-time startup, let the runner go **Idle**, restart the Mac when it is safe, and check the runner from another device before signing in to the Mac. Once the runner is **Idle** again, dispatch the workflow below to confirm it accepts a job.

## Find runners installed outside Runner Desk

1. Click **Find Runners**. Runner Desk checks common folders in your home directory and locations registered with macOS launchd, including official GitHub runner services.
2. If the runner is elsewhere, click **Choose Folder…** and select its installation folder or a parent folder. The scan looks for configured GitHub.com runners in that directory tree.
3. Click **Monitor** beside a result. The runner appears in the sidebar with its local and GitHub status. Its local listener logs are available in the same dashboard as your other runners.
4. Use **Forget** to remove the dashboard entry. External installations are monitored in place and remain under the control of their original installation.

## Test a GitHub Actions job

In a private test repository that can use the runner, add `.github/workflows/local-runner-smoke.yml` to the default branch. Use the custom label from setup if you chose a different one.

```yaml
name: Local macOS runner smoke test

on:
  workflow_dispatch:

permissions: {}

jobs:
  smoke:
    runs-on: [self-hosted, macOS, mac-local-test]
    steps:
      - name: Verify the local host
        shell: bash
        run: |
          sw_vers
          uname -m
          sleep 40
```

1. Wait for the dashboard to show **Running** and **Idle**. In GitHub, open **Actions → Local macOS runner smoke test → Run workflow**.
2. During the wait, check that the GitHub status changes to **Busy**. It should return to **Idle** when the workflow completes. The dashboard refreshes about every 12 seconds when it is open and no operation is in progress. **⌘R** refreshes it immediately.
3. Use **Stop** and confirm GitHub eventually shows **Offline**. Use **Start** and wait for **Idle** again. Use **Restart** with the runner idle to check that it reconnects.
4. For a background runner, quit Runner Desk and dispatch the workflow again to confirm the service accepts jobs while the app is closed.
5. Click **Remove…** when you finish. The app reports GitHub deregistration and local file cleanup separately. **Retry Removal** resumes any pending step. Removal deletes that runner’s work files and logs.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| GitHub CLI needs attention | Run `gh auth status --hostname github.com` as the same macOS user that opened Runner Desk. If Runner Desk cannot find `gh`, install it under `/opt/homebrew/bin` or `/usr/local/bin`. |
| GitHub refuses runner access | Check the repository or organization name, admin access, CLI scopes, and SSO. Organization runner groups also control which repositories can dispatch jobs. |
| GitHub is idle but the job stays queued | Compare every `runs-on` label with the dashboard, and check the organization runner group’s repository access. |
| The local service will not load | Launch the app in the signed-in GUI session. Choose a local folder accessible to your user and avoid moving the runner folder after setup. |
| Setup failed after registering on GitHub | Try **Retry Setup** first. If the app cannot recover the runner ID and reports a naming conflict, inspect the matching runner in GitHub Settings. Remove an orphaned entry there after verifying its identity, then retry. |
| You need more diagnostic detail | Inspect the runner’s `runner/_diag/` directory from Finder. GitHub’s `Runner_*.log` files cover the listener and `Worker_*.log` files cover jobs. Review them for sensitive data before sharing. |

Use **Product → Test** to run the offline tests for setup, status changes, lifecycle controls, cleanup retries, checksum validation, boot-time service configuration, and external runner discovery. They use local GitHub CLI, launchd, and administrator-command fixtures. The live workflow above verifies registration and job execution against GitHub.

[GitHub’s runner monitoring and troubleshooting guide](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/monitor-and-troubleshoot)


## Release a new version

The [release workflow](.github/workflows/release.yml) runs the macOS tests, builds both architectures, publishes a source archive and SHA-256 checksum, and updates the Homebrew formula from the published asset. The [Pages workflow](.github/workflows/pages.yml) deploys the download site from `docs/` after Pages is set to **GitHub Actions**.

1. Update `MARKETING_VERSION` in Xcode and add a changelog entry.
2. Push the version commit to `main` and then push the version tag, for example `v1.0.0`. The workflow also accepts an existing tag when run manually from `main`.
3. For a signed app ZIP and cask, set the repository variable `ENABLE_SIGNED_RELEASE` to `true` after adding these GitHub Actions secrets from the Apple Developer team that owns the Developer ID certificate.

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_P12_BASE64` | Base64-encoded export of the **Developer ID Application** certificate and its private key in PKCS #12 format |
| `MACOS_CERTIFICATE_PASSWORD` | Password for that PKCS #12 export |
| `APPLE_ID` | Apple Developer account email |
| `APPLE_TEAM_ID` | The 10-character Developer Team ID that issued the certificate |
| `APPLE_APP_SPECIFIC_PASSWORD` | An Apple app-specific password for notarization |

Enter these values in **Settings → Secrets and variables → Actions**. Keep the certificate export and credentials outside the repository. The workflow uses a temporary signing keychain, verifies both architectures, and publishes the ZIP after Apple accepts notarization and the ticket is stapled. [Apple’s direct distribution and notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution/)

For contributions, build and test with the **RunnerDesk** scheme. Report changes or bugs through [GitHub Issues](https://github.com/tsra0ne/RunnerDesk/issues).
