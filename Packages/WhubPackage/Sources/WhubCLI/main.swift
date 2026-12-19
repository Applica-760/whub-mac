import Foundation
import WhubCore

@MainActor
func run() throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.starts(with: ["host"]) {
        let operands = Array(arguments.dropFirst())
        guard operands.count == 1 else { throw CLIError.usage }
        try HostCommand.run(name: operands[0])
        return
    }
    if arguments.starts(with: ["wt", "create"]) {
        let operands = Array(arguments.dropFirst(2))
        guard operands.count == 2 else { throw CLIError.usage }
        try WorktreeCreate.run(projectName: operands[0], issueNumber: operands[1])
        return
    }
    if arguments.starts(with: ["pr", "create"]) {
        let operands = Array(arguments.dropFirst(2))
        guard operands.count == 2 else { throw CLIError.usage }
        try PRCreate.run(projectName: operands[0], issueNumber: operands[1])
        return
    }
    if arguments.starts(with: ["pr", "merge"]) {
        let operands = Array(arguments.dropFirst(2))
        guard operands.count == 2 else { throw CLIError.usage }
        try PRMerge.run(projectName: operands[0], issueNumber: operands[1])
        return
    }
    if arguments == ["projects"] {
        try printProjects()
        return
    }
    throw CLIError.usage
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
        + "       whub pr create <Project.name> <Issue.number>\n"
        + "       whub pr merge <Project.name> <Issue.number>\n"
    FileHandle.standardError.write(Data(usage.utf8))
    exit(2)
} catch {
    FileHandle.standardError.write(Data("whub: \(error.localizedDescription)\n".utf8))
    exit(1)
}
