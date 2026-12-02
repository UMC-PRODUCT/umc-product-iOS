//
//  StudyGroupDetailDTO.swift
//  ActivityData
//
//  Created by jaewon Lee on 6/7/26.
//

import Foundation
import ActivityDomain
import UMCFoundation

// MARK: - StudyGroupDetailDTO

/// 스터디 그룹 상세 응답 DTO
///
/// `GET /api/v1/study-groups/{studyGroupId}` · `GET /api/v1/study-groups/managed`
///
/// 서버 `StudyGroupResponse` 계약에 맞춘 키만 디코딩한다. 서버 식별자(`studyGroupId`,
/// `memberId`)는 정수로 내려오지만 전 레이어 `String` 통일 규칙에 따라 `String` 으로 받는다.
///
struct StudyGroupDetailDTO: Codable, Sendable, Equatable {

    // MARK: - Property

    let gisuId: String?
    let studyGroupId: String
    let name: String
    let studyPart: String
    let createdAt: String
    let mentors: [StudyGroupChallengerDTO]
    let members: [StudyGroupChallengerDTO]

    // MARK: - CodingKeys

    private enum CodingKeys: String, CodingKey {
        case gisuId
        case studyGroupId
        case name
        case studyPart
        case createdAt
        case mentors
        case members
    }

    // MARK: - Decodable

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        gisuId = container.decodeFlexibleStringOrNil(forKey: .gisuId)
        studyGroupId = container.decodeFlexibleStringOrNil(forKey: .studyGroupId) ?? ""
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        studyPart = try container.decodeIfPresent(String.self, forKey: .studyPart) ?? ""
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
        mentors = try container.decodeIfPresent(
            [StudyGroupChallengerDTO].self,
            forKey: .mentors
        ) ?? []
        members = try container.decodeIfPresent(
            [StudyGroupChallengerDTO].self,
            forKey: .members
        ) ?? []
    }

    // MARK: - Encodable

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(gisuId, forKey: .gisuId)
        try container.encode(studyGroupId, forKey: .studyGroupId)
        try container.encode(name, forKey: .name)
        try container.encode(studyPart, forKey: .studyPart)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encode(mentors, forKey: .mentors)
        try container.encode(members, forKey: .members)
    }
}

// MARK: - StudyGroupChallengerDTO

/// 스터디 그룹 소속 챌린저(파트장/스터디원) 정보 DTO
///
/// 서버 `StudyGroupMemberResponse` 계약에 맞춘 키를 디코딩한다.
struct StudyGroupChallengerDTO: Codable, Sendable, Equatable {

    // MARK: - Property

    let memberId: String
    let challengerId: String?
    let nickname: String?
    let memberName: String
    let schoolId: String
    let schoolName: String
    let profileImageURL: String?
    /// 베스트 워크북 표시 점수.
    ///
    /// - Note: 서버가 **아직 내려주지 않는 필드**라 실제 응답에서는 항상 `nil` 이며,
    ///   ``StudyGroupDetailDTO/toDomain(defaultGroupName:)`` 이 `0` 으로
    ///   폴백한다. 서버가 멤버별 값을 응답에 포함하면 코드 변경 없이 그대로 반영되도록 자리를
    ///   유지한다.
    let bestWorkbookPoint: Int?

    // MARK: - CodingKeys

    private enum CodingKeys: String, CodingKey {
        case memberId
        case challengerId
        case nickname
        case memberName
        case schoolId
        case schoolName
        case profileImageURL = "profileImageUrl"
        case bestWorkbookPoint
    }

    // MARK: - Decodable

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        memberId = container.decodeFlexibleStringOrNil(forKey: .memberId) ?? ""
        challengerId = container.decodeFlexibleStringOrNil(forKey: .challengerId)
        nickname = try container.decodeIfPresent(String.self, forKey: .nickname)
        memberName = try container.decodeIfPresent(String.self, forKey: .memberName) ?? ""
        schoolId = container.decodeFlexibleStringOrNil(forKey: .schoolId) ?? ""
        schoolName = try container.decodeIfPresent(String.self, forKey: .schoolName) ?? ""
        profileImageURL = try container.decodeIfPresent(String.self, forKey: .profileImageURL)
        bestWorkbookPoint = try container.decodeIntFlexibleIfPresent(forKey: .bestWorkbookPoint)
    }

    // MARK: - Encodable

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(memberId, forKey: .memberId)
        try container.encodeIfPresent(challengerId, forKey: .challengerId)
        try container.encodeIfPresent(nickname, forKey: .nickname)
        try container.encode(memberName, forKey: .memberName)
        try container.encode(schoolId, forKey: .schoolId)
        try container.encode(schoolName, forKey: .schoolName)
        try container.encodeIfPresent(profileImageURL, forKey: .profileImageURL)
        try container.encodeIfPresent(bestWorkbookPoint, forKey: .bestWorkbookPoint)
    }
}

// MARK: - toDomain

extension StudyGroupDetailDTO {

    func toDomain(defaultGroupName: String? = nil) -> StudyGroupInfo {
        let partType = UMCPartType(apiValue: studyPart) ?? .front(type: .ios)
        let parsedDate = StudyGroupDateParser.parse(createdAt) ?? Date()

        let mentorItems = mentors.map { makeMember(from: $0, role: .leader) }
        let memberItems = members.map { makeMember(from: $0, role: .member) }

        return StudyGroupInfo(
            serverID: studyGroupId,
            gisuId: gisuId,
            studyPart: studyPart,
            name: name.isEmpty ? (defaultGroupName ?? "") : name,
            part: partType,
            createdDate: parsedDate,
            mentors: mentorItems,
            members: memberItems
        )
    }

    private func makeMember(
        from challenger: StudyGroupChallengerDTO,
        role: StudyGroupMember.MemberRole
    ) -> StudyGroupMember {
        StudyGroupMember(
            serverID: challenger.memberId,
            challengerID: nonEmpty(challenger.challengerId),
            memberID: challenger.memberId.isEmpty ? nil : challenger.memberId,
            name: challenger.memberName,
            nickname: nonEmpty(challenger.nickname),
            university: challenger.schoolName,
            profileImageURL: nonEmpty(challenger.profileImageURL),
            role: role,
            bestWorkbookPoint: challenger.bestWorkbookPoint ?? 0
        )
    }

    private func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }
}

// MARK: - StudyGroupDateParser

// TODO: Core 승격 시 ISO8601DateParser 등 범용 이름으로 변경 - [26.06.19] jaewon
/// ISO 8601 날짜 문자열 파서.
///
/// 밀리초(fractional seconds) 포함 포맷을 먼저 시도하고, 실패하면 표준 포맷으로 재시도한다.
/// ``CurriculumDTO`` 의 `parsedStartsAt` / `parsedEndsAt` 에서도 쓰여 DTO 범위를 넘어선다.
enum StudyGroupDateParser {
    static func parse(_ value: String) -> Date? {
        ISO8601DateFormatter.withFractionalSeconds.date(from: value)
            ?? ISO8601DateFormatter.standard.date(from: value)
    }
}

extension ISO8601DateFormatter {
    static let withFractionalSeconds: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    static let standard: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
