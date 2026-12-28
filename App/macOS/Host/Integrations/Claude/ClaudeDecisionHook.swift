import Foundation

/// A decision can outlive Diffs. Keep its original input in Claude's hook process
/// and reconnect to the same bridge after a relaunch. Only the request is retried.
/// A broken connection must never deliver a partial answer or imply approval.
@MainActor
enum ClaudeDecisionHook {
    static func settings(bridge: AgentBridgeServer, endpoint: AgentBridgeServer.Endpoint) throws -> [String: Any] {
        // Keep the bearer token out of command lines, and the tool input off disk.
        let config = """
        url = "\(endpoint.url("claude"))"
        header = "Authorization: \(endpoint.authorization)"
        header = "Content-Type: application/json"
        """
        let file = try bridge.writePrivateFile(Data(config.utf8), named: "decision.curl")
        let path = file.path.replacing("'", with: "'\\''")
        // Claude owns the process and its timeout. Retry only transport failures,
        // leaving HTTP errors (e.g. a rejected request) to Claude's normal fallback.
        let command = """
        body=$(/bin/cat) || exit 1
        delay=1
        while true; do
          if answer=$(printf '%s' "$body" | /usr/bin/curl -q -fs --connect-timeout 5 --noproxy '*' --config '\(path)' --data-binary @-); then
            printf '%s' "$answer"
            exit 0
          else
            case $? in
              7|18|28|52|55|56) ;;
              *) exit 1 ;;
            esac
          fi
          /bin/sleep "$delay"
          if [ "$delay" -lt 8 ]; then delay=$((delay * 2)); fi
        done
        """
        return ["type": "command", "command": command, "timeout": 7 * 24 * 60 * 60]
    }
}
