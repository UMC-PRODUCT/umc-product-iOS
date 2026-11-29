//
//  FetchNotificationArchiveUseCase.swift
//  HomeDomain
//
//  Created by euijjang97 on 11/29/26.
//

public struct FetchNotificationArchiveUseCase: Sendable {
    private let repository: any NotificationArchiveRepositoryProtocol

    public init(repository: any NotificationArchiveRepositoryProtocol) {
        self.repository = repository
    }

    public func execute(cursor: String?) async throws -> NotificationArchivePage {
        try await repository.fetchPage(cursor: cursor)
    }
}
