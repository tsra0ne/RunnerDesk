import Foundation

struct BootService: Sendable {
    var administrator = URL(fileURLWithPath: "/usr/bin/osascript")

    static func configuration(label: String, package: URL, user: String, home: String) throws -> Data {
        guard !user.isEmpty, user != "root", home.hasPrefix("/") else {
            throw RunnerError("Choose a standard macOS user to run this service.")
        }
        let body: [String: Any] = [
            "Label": label,
            "UserName": user,
            "ProgramArguments": ["/bin/bash", package.appending(path: "bin/runsvc.sh").path],
            "WorkingDirectory": package.path,
            "EnvironmentVariables": ["PATH": Commands.toolPath, "HOME": home, "USER": user, "LOGNAME": user],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 20,
            "ExitTimeOut": 35
        ]
        return try PropertyListSerialization.data(fromPropertyList: body, format: .xml, options: 0)
    }

    static func plistPath(for record: RunnerRecord) -> String {
        "/Library/LaunchDaemons/\(record.launchLabel).plist"
    }

    func start(_ record: RunnerRecord, package: URL, restart: Bool = false) async throws {
        guard getuid() != 0, let account = getpwuid(getuid()) else {
            throw RunnerError("Open Runner Desk as the macOS user who owns this runner.")
        }
        let user = String(cString: account.pointee.pw_name)
        let home = String(cString: account.pointee.pw_dir)
        let data = try Self.configuration(label: record.launchLabel, package: package, user: user, home: home)
        let prefix = Self.commandPrefix(for: record)
        let active = restart ? Self.unloadIfPresent : """
        if /bin/launchctl print "$target" >/dev/null 2>&1; then
          exec /bin/launchctl kickstart "$target"
        fi
        """
        let command = prefix + "\n" + active + "\n" + """
        tmp=$(/usr/bin/mktemp /Library/LaunchDaemons/.runnerdesk.XXXXXXXX)
        trap '/bin/rm -f "$tmp"' EXIT
        /usr/bin/printf '%s' '\(data.base64EncodedString())' | /usr/bin/base64 -D > "$tmp"
        /usr/bin/plutil -lint "$tmp" >/dev/null
        /usr/sbin/chown root:wheel "$tmp"
        /bin/chmod 644 "$tmp"
        /bin/mv -f "$tmp" "$file"
        if ! /bin/launchctl bootstrap system "$file"; then
          /bin/rm -f "$file"
          exit 1
        fi
        """
        try await authorize(command, prompt: restart ? "Restart the Runner Desk startup service." : "Install and start the Runner Desk startup service.")
    }

    func stop(_ record: RunnerRecord) async throws {
        let command = Self.commandPrefix(for: record) + "\n" + Self.unloadIfPresent + "\n" + """
        /bin/rm -f "$file"
        """
        try await authorize(command, prompt: "Stop and remove the Runner Desk startup service.")
    }

    private static func commandPrefix(for record: RunnerRecord) -> String {
        // The protected path and launchd label use only the app prefix and the record UUID.
        """
        set -eu
        file='\(plistPath(for: record))'
        target='system/\(record.launchLabel)'
        """
    }

    private static let unloadIfPresent = """
    if /bin/launchctl print "$target" >/dev/null 2>&1; then
      if ! /bin/launchctl bootout "$target"; then
        if /bin/launchctl print "$target" >/dev/null 2>&1; then exit 1; fi
      fi
    fi
    """

    private func authorize(_ command: String, prompt: String) async throws {
        let source = """
        on run argv
            do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges
        end run
        """
        let result = try await Commands.run(administrator, ["-e", source, "--", command, prompt], timeout: 180)
        if result.status == 0 { return }
        if result.diagnostic.contains("(-128)") {
            throw RunnerError("Administrator approval was canceled. Choose Start to try again.")
        }
        throw RunnerError("macOS could not change the boot-time service. Check administrator access, background item settings, and access to the runner folder.")
    }
}
