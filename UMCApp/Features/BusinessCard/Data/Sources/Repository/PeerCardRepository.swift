//
//  PeerCardRepository.swift
//  BusinessCardData
//
//  Created by One on 8/16/26.
//

import Foundation
import Moya
import CoreNetwork
import CoreDomain
import UMCFoundation
import BusinessCardDomain

/// QR 딥링크 명함 복원과 받은 명함의 공개 정보 조회 저장소.
///
/// 서버는 `/member/me`와 `/member/profile/{memberId}`에 **같은 응답 스키마**를 쓰고,
/// 타인 경로만 `toPublic()`으로 email·상벌점을 지운다. 그래서 내 명함이 쓰는 변환 체인
/// (``MemberProfileResponseDTO/toDomain()`` → ``Profile/toMyCard()``)을 그대로 재사용한다.
///
/// - Important: 응답에 `roles`·`challengerRecords`가 비어 있으면 기수를 세울 근거가 없다.
///   예전에는 그 자리를 `part = .admin`, `generation = "0"`으로 메워 「운영진 · 0기」 명함이
///   에러 없이 저장됐다. 지금은 ``MyCard/validate()``가 그 응답을 실패로 돌린다 (#1223) —
///   근본 원인인 「명함 전용 공개 API 부재」는 서버 협의가 남아 있다.
public final class PeerCardRepository: PeerCardRepositoryProtocol, @unchecked Sendable {

    // MARK: - Property

    private let networkRequesting: any BusinessCardNetworkRequesting
    private let decoder = JSONDecoder()

    // MARK: - Init

    /// 운영 이니셜라이저.
    public convenience init(adapter: MoyaNetworkAdapter) {
        self.init(networkRequesting: adapter)
    }

    /// 테스트 seam 주입용 (baseURL fatalError 회피 — ``ActivityStatRepository`` 선례).
    init(networkRequesting: any BusinessCardNetworkRequesting) {
        self.networkRequesting = networkRequesting
    }

    // MARK: - Function

    public func fetchCard(memberId: String) async throws -> MyCard {
        let dto: MemberProfileResponseDTO = try await fetchProfile(memberId: memberId)
        return try dto.toDomain().toMyCard()
    }

    public func fetchPublicFields(memberId: String) async throws -> PeerCardPublicFields {
        let dto: PeerCardPublicFieldsDTO = try await fetchProfile(memberId: memberId)
        guard dto.id == memberId else { throw BusinessCardError.invalidCardLink }
        let links: [CardLinkType: String?] = [
            .github: dto.profile?.github,
            .linkedIn: dto.profile?.linkedIn,
            .blog: dto.profile?.blog,
            .instagram: dto.profile?.instagram,
            .personal: dto.profile?.personal,
        ]
        return PeerCardPublicFields(
            avatarURL: dto.profileImageLink,
            links: links.compactMapValues { $0 }
        )
    }

    private func fetchProfile<T: Codable>(memberId: String) async throws -> T {
        guard !memberId.isEmpty else { throw BusinessCardError.invalidCardLink }
        let response = try await networkRequesting.request(
            BusinessCardRouter.getMemberProfile(memberId: memberId)
        )
        return try decodeAbsorbingWrapper(from: response.data)
    }

    // MARK: - Private Function

    /// `APIResponse` 래핑·raw 양쪽 응답을 흡수한다 (``ActivityStatRepository`` 선례).
    private func decodeAbsorbingWrapper<T: Codable>(from data: Data) throws -> T {
        if let wrapped = try? decoder.decode(APIResponse<T>.self, from: data),
           let result = try? wrapped.unwrap() {
            return result
        }
        return try decoder.decode(T.self, from: data)
    }
}

private struct PeerCardPublicFieldsDTO: Codable {
    let id: String
    let profileImageLink: String?
    let profile: MemberProfileExternalLinksDTO?

    private enum CodingKeys: String, CodingKey {
        case id, profileImageLink, profile
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeFlexibleString(forKey: .id)
        profileImageLink = try container.decodeIfPresent(String.self, forKey: .profileImageLink)
        profile = try container.decodeIfPresent(MemberProfileExternalLinksDTO.self, forKey: .profile)
    }
}
