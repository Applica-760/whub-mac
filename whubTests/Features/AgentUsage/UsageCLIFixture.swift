import Foundation

@MainActor
func withUsageCLI<Result>(_ script: String, run: (String) async throws -> Result) async throws -> Result {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("usage-cli")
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

func codexUsageCLI() -> String {
    """
    #!/usr/bin/python3 -I
    import json, os, sys, time
    from pathlib import Path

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
    with (directory / "usage-requests").open("a") as log:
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
        "primary": {"windowDurationMins": 300, "usedPercent": 75, "resetsAt": \(Int(UsageCLITestData.fiveHourReset))},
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
    print(json.dumps({"id": request_id, **response}), flush=True)
    sys.stdin.read()
    """
}

func claudeUsageCLI(fractionalSeconds: Bool = false) -> String {
    let formatter = ISO8601DateFormatter()
    if fractionalSeconds { formatter.formatOptions.insert(.withFractionalSeconds) }
    let shortReset = formatter.string(from: Date(timeIntervalSince1970: UsageCLITestData.fiveHourReset))
    let weeklyReset = formatter.string(from: Date(timeIntervalSince1970: UsageCLITestData.weeklyReset))

    return """
    #!/usr/bin/python3 -I
    import json, sys

    def reply(subtype, result):
        message = json.loads(sys.stdin.readline())
        if message["type"] != "control_request" or message["request"]["subtype"] != subtype:
            sys.exit(1)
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
