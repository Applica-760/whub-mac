import Foundation

@MainActor
func withUsageCLI<Result>(_ script: String, run: (String) async throws -> Result) async throws -> Result {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("codex")
    try script.write(to: executable, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    return try await run(executable.path)
}

let codexUsageCLI = """
#!/usr/bin/python3 -I
import json, sys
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
requests = Path(sys.argv[0]).with_name("usage-requests")
with requests.open("a") as log:
    log.write("usage\\n")
account = {
    "limitId": "codex",
    "primary": {"windowDurationMins": 300, "usedPercent": 75, "resetsAt": 1800000000},
    "secondary": {"windowDurationMins": 10080, "usedPercent": 40, "resetsAt": 1800345600}
}
other = {"limitId": "other", "primary": {"windowDurationMins": 300, "usedPercent": 10}}
reply("account/rateLimits/read", {
    "rateLimits": account,
    "rateLimitsByLimitId": {"other": other, "codex": account}
})
sys.stdin.read()
"""
