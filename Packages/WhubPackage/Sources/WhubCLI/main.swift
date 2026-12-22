import Foundation
import WhubCore

@MainActor
func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard let command = arguments.first else { throw CLIError.usage }
    let rest = Array(arguments.dropFirst())

    switch command {
    case "projects":
        guard rest.isEmpty else { throw CLIError.usage }
        try printProjects()
    case "host":
        guard rest.count == 1 else { throw CLIError.usage }
        try HostCommand.run(name: rest[0])
    case "wt":
        try runWorktreeCommand(rest)
    case "pr":
        try runPRCommand(rest)
    default:
        throw CLIError.usage
    }
}

@MainActor
private func runWorktreeCommand(_ arguments: [String]) throws {
    guard let subcommand = arguments.first else { throw CLIError.usage }
    let operands = Array(arguments.dropFirst())
    guard operands.count == 2 else { throw CLIError.usage }

    switch subcommand {
    case "create":
        try WorktreeCreate.run(projectName: operands[0], issueNumber: operands[1])
    case "rm":
        try WorktreeRemove.run(projectName: operands[0], issueNumber: operands[1])
    default:
        throw CLIError.usage
    }
}

@MainActor
private func runPRCommand(_ arguments: [String]) throws {
    guard let subcommand = arguments.first else { throw CLIError.usage }
    let operands = Array(arguments.dropFirst())
    guard operands.count == 2 else { throw CLIError.usage }

    switch subcommand {
    case "create":
        try PRCreate.run(projectName: operands[0], issueNumber: operands[1])
    case "merge":
        try PRMerge.run(projectName: operands[0], issueNumber: operands[1])
    default:
        throw CLIError.usage
    }
}

@MainActor
private func printProjects() throws {
    let container = try Container.make()
    let store = ProjectStore(context: container.mainContext)
    let names = try store.fetchProjects().map(\.name)
    let data = try JSONEncoder().encode(names)
    print(String(decoding: data, as: UTF8.self))
}

enum CLIError: Error {
    case usage
}

do {
    try run()
} catch CLIError.usage {
    let usage = "usage: whub projects\n"
        + "       whub host <Host.name>\n"
        + "       whub wt create <Project.name> <Issue.number>\n"
        + "       whub wt rm <Project.name> <Issue.number>\n"
        + "       whub pr create <Project.name> <Issue.number>\n"
        + "       whub pr merge <Project.name> <Issue.number>\n"
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("whub: \(error.localizedDescription)\n".utf8))
    exit(1)
}
