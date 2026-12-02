//
//  NotificationArchiveRepositoryTests.swift
//  HomeDataTests
//
//  Created by euijjang97 on 11/29/26.
//

import Foundation
import Moya
import Testing
@testable import HomeData

struct NotificationArchiveRepositoryTests {
    @Test("서버의 64비트 ID, 커서와 비어 있는 링크를 그대로 읽는다")
    func decodesHistory() async throws {
        let network = StubArchiveNetwork(data: Data("""
        {
          "success": true,
          "result": {
            "content": [
              {
                "notificationId": 9223372036854775807,
                "title": "공지", "body": "공지 본문", "imageUrl": null, "deepLink": null,
                "createdAt": "2026-11-29T10:00:00.123456Z"
              }
            ],
            "nextCursor": "9223372036854775806",
            "hasNext": true
          }
        }
        """.utf8))
        let repository = NotificationArchiveRepository(networkRequesting: network)
        let result = try await repository.fetchPage(cursor: nil)
        let notice = try #require(result.content.first)

        #expect(notice.id == "9223372036854775807")
        #expect(notice.imageURL == nil)
        #expect(notice.deepLink == nil)
        let baseDate = try #require(
            ISO8601DateFormatter().date(from: "2026-11-29T10:00:00Z")
        )
        #expect(abs(notice.createdAt.timeIntervalSince(baseDate) - 0.123) < 0.001)
        #expect(result.nextCursor == "9223372036854775806")
    }

    @Test("첫 페이지는 커서를 보내지 않고 다음 페이지는 응답 커서를 그대로 보낸다")
    func notificationQuery() throws {
        let firstPage = HomeRouter.getNotificationArchive(cursor: nil)
        #expect(firstPage.path == "/api/v1/notifications")
        #expect(firstPage.method == .get)
        guard case .requestPlain = firstPage.task else {
            Issue.record("첫 페이지에는 쿼리가 없어야 함")
            return
        }
        guard case let .requestParameters(parameters, _) = HomeRouter
            .getNotificationArchive(cursor: "9223372036854775806").task else {
            Issue.record("다음 페이지에는 커서 쿼리가 있어야 함")
            return
        }
        #expect(parameters["cursor"] as? String == "9223372036854775806")
    }
}

private struct StubArchiveNetwork: HomeNetworkRequesting {
    let data: Data

    func request<T: TargetType>(_ target: T) async throws -> Response {
        Response(statusCode: 200, data: data)
    }
}
