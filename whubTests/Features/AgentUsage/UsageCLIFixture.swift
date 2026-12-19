import Foundation

@MainActor
func withUsageCLI<Result>(_ script: String, name: String = "usage-cli", run: (String) async throws -> Result) async throws -> Result {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent(name)
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return try await run(executable.path)
}

enum UsageCLITestData {
    static let remaining: [Double?] = [25, 60]
    static let claudeFiveHourUsed = 32.5
    static let claudeWeeklyUsed = 75.0
    static let claudeRemaining: [Double?] = [67.5, 25]
    static let claudeOtherUsed = 100
    static let agyRemaining: [Double?] = [37.5, 80]
    static let copilotRemaining = 62.5
    static let copilotReset: TimeInterval = 1_800_000_000
    static let fiveHourReset: TimeInterval = 1_800_000_000
    static let weeklyReset: TimeInterval = 1_800_345_600
    static let turns = 2
    static let followUps = 2
    static let gateTimeoutSeconds = 15
    static let gatePollSeconds = 0.01
    static let errorCode = -32603
}

struct UsageCLIControls {
    private let directory: URL

    init(executable: String) {
        directory = URL(fileURLWithPath: executable).deletingLastPathComponent()
    }

    var requestPIDs: [Int32] {
        let log = directory.appendingPathComponent("usage-requests")
        let contents = try? String(contentsOf: log, encoding: .utf8)
        return contents?.split(separator: "\n").compactMap { Int32($0) } ?? []
    }

    private var startupTrace: URL { directory.appendingPathComponent("startup-events") }

    func shareStartupTrace(with executables: String...) throws {
        for executable in executables {
            let other = UsageCLIControls(executable: executable)
            try FileManager.default.createSymbolicLink(at: other.startupTrace, withDestinationURL: startupTrace)
        }
    }

    func startupEvents() throws -> [String] {
        try String(contentsOf: startupTrace, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    func failNextRequest() throws {
        try Data().write(to: directory.appendingPathComponent("fail-next"))
    }

    func holdNextRequest() throws {
        try Data().write(to: directory.appendingPathComponent("hold-next"))
    }

    func releaseRequest() throws {
        try FileManager.default.removeItem(at: directory.appendingPathComponent("hold-next"))
    }
}

private let usageCLIHeader = """
#!/usr/bin/python3 -I
import sys, time
from pathlib import Path

def startup_event(name):
    executable = Path(sys.argv[0])
    with (executable.parent / "startup-events").open("a") as log:
        log.write(f"{executable.name}:{name}\\n")

startup_event("start")
"""

func codexUsageCLI(refreshedFiveHourUsed: Int = 75) -> String {
    """
    \(usageCLIHeader)
    import json, os

    def request(method):
        message = json.loads(sys.stdin.readline())
        if message["method"] != method:
            sys.exit(1)
        return message

    def reply(method, result):
        print(json.dumps({"id": request(method)["id"], "result": result}), flush=True)

    reply("initialize", {"userAgent": "fixture"})
    request("initialized")
    directory = Path(sys.argv[0]).parent
    request_id = request("account/rateLimits/read")["id"]
    requests = directory / "usage-requests"
    five_hour_used = \(refreshedFiveHourUsed) if requests.exists() else 75
    with requests.open("a") as log:
        print(os.getpid(), file=log)
    hold = directory / "hold-next"
    deadline = time.monotonic() + \(UsageCLITestData.gateTimeoutSeconds)
    while hold.exists():
        if time.monotonic() >= deadline:
            sys.exit(1)
        time.sleep(\(UsageCLITestData.gatePollSeconds))
    fail = directory / "fail-next"
    account = {
        "limitId": "codex",
        "primary": {"windowDurationMins": 300, "usedPercent": five_hour_used, "resetsAt": \(Int(UsageCLITestData.fiveHourReset))},
        "secondary": {"windowDurationMins": 10080, "usedPercent": 40, "resetsAt": \(Int(UsageCLITestData.weeklyReset))}
    }
    other = {"limitId": "other", "primary": {"windowDurationMins": 300, "usedPercent": 10}}
    if fail.exists():
        fail.unlink()
        response = {"error": {"code": \(UsageCLITestData.errorCode), "message": "fixture failure"}}
    else:
        response = {"result": {
            "rateLimits": account,
            "rateLimitsByLimitId": {"other": other, "codex": account}
        }}
    startup_event("response")
    print(json.dumps({"id": request_id, **response}), flush=True)
    sys.stdin.read()
    """
}

func claudeUsageCLI(fractionalSeconds: Bool = false, resetOffset: TimeInterval = 0) -> String {
    let formatter = ISO8601DateFormatter()
    if fractionalSeconds { formatter.formatOptions.insert(.withFractionalSeconds) }
    let shortReset = formatter.string(from: Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset + resetOffset))
    let weeklyReset = formatter.string(from: Date(timeIntervalSince1970: UsageCLITestData.weeklyReset + resetOffset))

    return """
    \(usageCLIHeader)
    import json, os

    def reply(subtype, result):
        message = json.loads(sys.stdin.readline())
        if message["type"] != "control_request" or message["request"]["subtype"] != subtype:
            sys.exit(1)
        if subtype == "get_usage":
            with (Path(sys.argv[0]).parent / "usage-requests").open("a") as log:
                print(os.getpid(), file=log)
            startup_event("response")
        response = {"subtype": "success", "request_id": message["request_id"], "response": result}
        print(json.dumps({"type": "control_response", "response": response}), flush=True)

    reply("initialize", {})
    reply("get_usage", {
        "rate_limits_available": True,
        "rate_limits": {
            "five_hour": {"utilization": \(UsageCLITestData.claudeFiveHourUsed), "resets_at": "\(shortReset)"},
            "seven_day": {"utilization": \(UsageCLITestData.claudeWeeklyUsed), "resets_at": "\(weeklyReset)"},
            "seven_day_opus": {"utilization": \(UsageCLITestData.claudeOtherUsed)},
            "seven_day_sonnet": {"utilization": \(UsageCLITestData.claudeOtherUsed)},
            "extra_usage": {"is_enabled": True, "utilization": \(UsageCLITestData.claudeOtherUsed)}
        }
    })
    sys.stdin.read()
    """
}

func agyUsageCLI() -> String {
    let formatter = ISO8601DateFormatter()
    let shortReset = formatter.string(from: Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset))
    let weeklyReset = formatter.string(from: Date(timeIntervalSince1970: UsageCLITestData.weeklyReset))
    return """
    \(usageCLIHeader)
    import json

    if sys.argv[1:] != ["usage", "--json"]:
        sys.exit(1)

    def bucket(id, name, window, remaining, reset):
        return {"id": id, "name": name, "window": window, "remaining_fraction": remaining, "reset_time": reset}

    groups = [
        {"name": "Claude and GPT models", "buckets": [
            bucket("3p-weekly", "Weekly", "weekly", 0.1, "\(weeklyReset)"),
            bucket("3p-5h", "5-hour", "5h", 0.2, "\(shortReset)")
        ]},
        {"name": "Gemini Models", "buckets": [
            bucket("gemini-weekly", "Weekly", "weekly", 0.8, "\(weeklyReset)"),
            bucket("gemini-5h", "5-hour", "5h", 0.375, "\(shortReset)")
        ]}
    ]
    startup_event("response")
    print(json.dumps({"command": {"data": {"groups": groups}}}))
    """
}

func copilotUsageCLI(tokenBasedBilling: Bool = true) -> String {
    let reset = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: UsageCLITestData.copilotReset))
    return #"""
    \#(usageCLIHeader)
    import json

    stream = sys.stdin.buffer
    headers = {}
    while (line := stream.readline()) != b"\r\n":
        if not line:
            sys.exit(1)
        name, value = line.split(b":", 1)
        headers[name.lower()] = value.strip()
    request = json.loads(stream.read(int(headers[b"content-length"])))
    if request["jsonrpc"] != "2.0" or request["method"] != "account.getQuota":
        sys.exit(1)

    quota = {
        "hasQuota": True,
        "isUnlimitedEntitlement": False,
        "tokenBasedBilling": \#(tokenBasedBilling ? "True" : "False"),
        "entitlementRequests": 1000,
        "usedRequests": 250,
        "remainingPercentage": \#(UsageCLITestData.copilotRemaining),
        "resetDate": "\#(reset)"
    }
    snapshots = {
        "chat": {**quota, "remainingPercentage": 88},
        "completions": {**quota, "remainingPercentage": 99},
        "premium_interactions": quota
    }
    response = {"jsonrpc": "2.0", "id": request["id"], "result": {"quotaSnapshots": snapshots}}
    body = json.dumps(response).encode()
    startup_event("response")
    sys.stdout.buffer.write(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
    sys.stdout.buffer.flush()
    stream.read()
    """#
}
