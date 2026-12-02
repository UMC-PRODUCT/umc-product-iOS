//
//  MemberSummaryResponseDTO.swift
//  AuthData
//
//  Created by euijjang97 on 9/19/26.
//

import CoreDomain
import CoreNetwork
import UMCFoundation

/// 내 종합 정보 조회 응답 DTO
///
/// `GET /api/v2/member/me` (서버 `MemberSummaryV2Response`)
///
/// 비밀번호 등록/변경 여부와 활성 기수 직책을 읽는다.
public struct MemberSummaryResponseDTO: Codable, Sendable, Equatable {

    // MARK: - Property

    /// 로컬(이메일/비밀번호) 자격증명 보유 여부
    public let hasLocalCredential: Bool
    private let roles: [MemberProfileRoleDTO]?

    public var challengerRoles: [ProfileRole]? {
        roles?.map { $0.toDomain() }
    }

    private enum CodingKeys: String, CodingKey {
        case hasLocalCredential
        case challengerRoles
    }

    // MARK: - Init

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 키가 빠지면 기존 동작(#1446 「비밀번호 변경」)을 유지하는 쪽으로 둔다.
        hasLocalCredential = try container.decodeBoolFlexibleIfPresent(
            forKey: .hasLocalCredential
        ) ?? true
        roles = try? container.decodeIfPresent(
            [MemberProfileRoleDTO].self, forKey: .challengerRoles
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hasLocalCredential, forKey: .hasLocalCredential)
        try container.encodeIfPresent(roles, forKey: .challengerRoles)
    }
}
