//
//  NotificationArchiveRepository.swift
//  HomeData
//
//  Created by euijjang97 on 11/29/26.
//

import CoreNetwork
import Foundation
import HomeDomain
import UMCFoundation

public final class NotificationArchiveRepository: NotificationArchiveRepositoryProtocol,
    @unchecked Sendable {

    private let networkRequesting: any HomeNetworkRequesting

    public convenience init(adapter: MoyaNetworkAdapter) {
        self.init(networkRequesting: adapter)
    }

    init(networkRequesting: any HomeNetworkRequesting) {
        self.networkRequesting = networkRequesting
    }

    public func fetchPage(cursor: String?) async throws -> NotificationArchivePage {
        let response = try await networkRequesting.request(
            HomeRouter.getNotificationArchive(cursor: cursor)
        )
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            guard let date = ServerDateTimeConverter.parseUTCDateTime(value) else {
                throw DecodingError.dataCorruptedError(
                    in: container, debugDescription: "Expected a server notification date"
                )
            }
            return date
        }
        let page = try decoder.decode(APIResponse<NotificationArchivePageDTO>.self, from: response.data)
            .unwrap()
        return NotificationArchivePage(
            content: page.content.map(\.notification),
            nextCursor: page.hasNext ? page.nextCursor : nil
        )
    }
}

private struct NotificationArchivePageDTO: Codable {
    let content: [NotificationArchiveItemDTO]
    let nextCursor: String?
    let hasNext: Bool

    private enum CodingKeys: String, CodingKey {
        case content, nextCursor, hasNext
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        content = try container.decode([NotificationArchiveItemDTO].self, forKey: .content)
        nextCursor = try container.decodeNotificationIdentifier(forKey: .nextCursor)
        hasNext = try container.decode(Bool.self, forKey: .hasNext)
        if hasNext && (nextCursor?.isEmpty ?? true) {
            throw DecodingError.dataCorruptedError(
                forKey: .nextCursor, in: container, debugDescription: "Missing next page cursor"
            )
        }
    }
}

private struct NotificationArchiveItemDTO: Codable {
    let notificationId: String
    let title: String
    let body: String
    let imageUrl: String?
    let deepLink: String?
    let createdAt: Date

    private enum CodingKeys: String, CodingKey {
        case notificationId, title, body, imageUrl, deepLink, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard let id = try container.decodeNotificationIdentifier(forKey: .notificationId),
              !id.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .notificationId, in: container, debugDescription: "Missing notification ID"
            )
        }
        notificationId = id
        title = try container.decode(String.self, forKey: .title)
        body = try container.decode(String.self, forKey: .body)
        imageUrl = try container.decodeIfPresent(String.self, forKey: .imageUrl)
        deepLink = try container.decodeIfPresent(String.self, forKey: .deepLink)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
    }

    var notification: ArchivedNotification {
        ArchivedNotification(
            id: notificationId,
            title: title,
            body: body,
            imageURL: imageUrl.flatMap { URL(string: $0) },
            deepLink: deepLink.flatMap { URL(string: $0) },
            createdAt: createdAt
        )
    }
}

private extension KeyedDecodingContainer {
    // 커서와 ID를 부동소수점으로 폴백하면 서버의 64비트 정수가 손실된다.
    func decodeNotificationIdentifier(forKey key: Key) throws -> String? {
        if let value = try? decode(String.self, forKey: key) { return value }
        return try decodeIfPresent(Int64.self, forKey: key).map(String.init)
    }
}
