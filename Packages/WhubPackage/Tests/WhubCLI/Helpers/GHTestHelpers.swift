@testable import WhubCLI

func optionValue(_ flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else {
        return nil
    }
    return arguments[index + 1]
}

func missingIssueGH(
    issueNumber: String,
    onCall: @escaping ([String]) -> Void = { _ in }
) -> GHCommand.Runner {
    { arguments in
        onCall(arguments)
        return GHCommandResult(
            status: 1,
            standardError: "GraphQL: Could not resolve to an issue or pull request with the number of \(issueNumber). (repository.issue)\n"
        )
    }
}
