//
//  NotificationArchivePage.swift
//  HomeDomain
//
//  Created by euijjang97 on 11/29/26.
//

import Foundation

public struct ArchivedNotification: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let body: String
    public let imageURL: URL?
    public let deepLink: URL?
    public let createdAt: Date

    public init(
        id: String,
        title: String,
        body: String,
        imageURL: URL?,
        deepLink: URL?,
        createdAt: Date
    ) {
        self.id = id
        self.title = title
        self.body = body
        self.imageURL = imageURL
        self.deepLink = deepLink
        self.createdAt = createdAt
    }
}

public struct NotificationArchivePage: Sendable {
    public let content: [ArchivedNotification]
    public let nextCursor: String?

    public init(content: [ArchivedNotification], nextCursor: String?) {
        self.content = content
        self.nextCursor = nextCursor
    }
}

public protocol NotificationArchiveRepositoryProtocol: Sendable {
    func fetchPage(cursor: String?) async throws -> NotificationArchivePage
}
