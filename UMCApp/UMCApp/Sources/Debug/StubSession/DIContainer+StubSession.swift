//
//  DIContainer+StubSession.swift
//  UMCApp
//
//  Created by jaewon Lee on 8/3/26.
//

#if DEBUG
import ActivityDomain
import AuthDomain
import BusinessCardDomain
import CommunityData
import CommunityDomain
import CoreDI
import CoreDomain
import HomeDomain
import MyPageDomain
import NoticeDomain
import os.log

extension DIContainer {

    /// stub 세션용 Repository 오버라이드를 등록한다.
    ///
    /// `DIContainer.register`는 마지막 등록이 이기므로(last-wins), 실제 의존성 등록이 모두
    /// 끝난 뒤 · 최초 `resolve` 이전(= `UMCAppApp.init()` 내부)에 호출해야 한다.
    /// Repository 계층만 교체하므로 UseCase/도메인 로직(승인 판정, 프로필 동기화,
    /// 최근 공지 5건 절삭 등)은 실물 그대로 동작한다.
    func registerStubSessionOverrides() {
        register(NoticeEditorPolicyAvailability.self) {
            NoticeEditorPolicyAvailability { false }
        }
        register(ActiveMemberRolesRepository.self) { StubActiveMemberRolesRepository() }
        register(AuthRepositoryProtocol.self) {
            StubAuthRepository()
        }
        register(MemberReportRepositoryProtocol.self) { StubMemberReportRepository() }
        register(MemberBlockRepositoryProtocol.self) { StubMemberBlockRepository() }
        register(MemberProfileRepositoryProtocol.self) {
            StubMemberProfileRepository()
        }
        register(HomeRepositoryProtocol.self) {
            StubHomeRepository()
        }
        register(NotificationArchiveRepositoryProtocol.self) {
            StubNotificationArchiveRepository()
        }
        register(ScheduleRepositoryProtocol.self) {
            StubScheduleRepository()
        }
        register(ScheduleCapabilitiesRepositoryProtocol.self) {
            StubScheduleCapabilitiesRepository()
        }
        register(NoticeRepositoryProtocol.self) {
            StubNoticeRepository()
        }
        register(StudyRepositoryProtocol.self) {
            StubStudyRepository()
        }
        register(MemberRepositoryProtocol.self) {
            StubMemberRepository()
        }
        register(MemberAdministrationRepositoryProtocol.self) {
            StubMemberAdministrationRepository()
        }
        register(ChallengerAttendanceRepositoryProtocol.self) {
            StubAttendanceRepository()
        }
        register(OperatorAttendanceRepositoryProtocol.self) {
            StubAttendanceRepository()
        }
        // 명함 연락처·링크(#1678)는 실서버 명함 API를 쓰므로 stub 세션에서는 두 저장소가
        // 같은 메모리 값을 보게 한다.
        register(CardContactSettingsRepositoryProtocol.self) {
            StubCardContactSettingsRepository()
        }
        register(BusinessCardRepositoryProtocol.self) {
            StubBusinessCardRepository()
        }
        // 실시간(STOMP)은 그대로 둔다 — 교체하면 재연결·백필 경로를 stub 모드에서 못 밟는다.
        register(CommunityThreadRepositoryProtocol.self) {
            MockCommunityThreadRepository()
        }
        register(ThreadMemberProfileRepositoryProtocol.self) {
            StubThreadMemberProfileRepository()
        }

        Logger(subsystem: "UMCApp", category: "StubSession")
            .notice("""
                Stub 세션 모드 활성화 — 인증·홈·공지·스터디·멤버·출석·커뮤니티 데이터가 픽스처로 \
                대체됩니다. 커뮤니티 실시간(STOMP)만 실서버라 메시지 전송은 15초 뒤 실패합니다.
                """)
    }
}
/// 미리보기 세션에서 실제 계정의 차단 관계를 변경하지 않는다.
private actor StubMemberBlockRepository: MemberBlockRepositoryProtocol {
    private var memberIds: Set<String> = []
    func fetchBlockedMemberIds() async throws -> Set<String> { memberIds }
    func setBlocked(_ blocked: Bool, memberId: String) async throws -> Bool {
        if blocked { memberIds.insert(memberId) } else { memberIds.remove(memberId) }
        return blocked
    }
}

/// 더미 세션에서는 실제 사용자에게 신고를 전송하지 않는다.
private struct StubMemberReportRepository: MemberReportRepositoryProtocol {
    func report(memberId: String, draft: MemberReportDraft) async throws {
        throw MemberReportError.unavailableSession
    }
}

#endif
