import CoreDI
import CoreDomain
import Foundation
import NoticeDomain
import Testing
import UIKit
import UMCFoundation

@testable import NoticePresentation

private enum Failure: Error { case injected }
private struct GenerationRepository: ChallengerGenRepositoryProtocol {
    func replaceMappings(_ pairs: [(gen: String, gisuId: String)]) throws {}
    func fetchGenGisuIdPairs() throws -> [(gen: String, gisuId: String)] { [] }
}
private final class WriteUseCase: NoticeUseCaseProtocol {
    var createCount = 0
    var detailFetchCount = 0
    var detailError: Error?
    var createError: Error?
    var imageUpload: CheckedContinuation<String, Never>?
    var linkUpdate: CheckedContinuation<Void, Never>?
    var waitsForLinkUpdate = false
    var updateCount = 0
    var targetInfo: NoticeTargetInfo?
    var voteCount = 0
    var failLinks = false
    var failVote = false
    var persistVoteBeforeFailure = false
    var storedVote: NoticeVote?
    var failImages = false
    var imageUpdates: [[String]] = []
    var detail: NoticeDetail {
        NoticeDetail(
            id: "42", generation: "1", scope: .central, category: .general,
            isMustRead: true, title: "title", content: "body", authorID: "1",
            authorName: "writer", authorImageURL: nil, createdAt: .now, updatedAt: nil,
            targetAudience: .all(generation: "1", scope: .central), hasPermission: true,
            images: [], links: [], vote: storedVote
        )
    }
    func uploadNoticeAttachmentImage(imageData: Data, fileName: String?) async throws -> String {
        await withCheckedContinuation { imageUpload = $0 }
    }
    func createNotice(
        title: String,
        content: String,
        shouldNotify: Bool,
        targetInfo: NoticeTargetInfo,
        links: [String],
        imageIds: [String]
    ) async throws -> NoticeDetail {
        createCount += 1
        self.targetInfo = targetInfo
        if let createError { throw createError }
        return detail
    }
    func addVote(
        noticeId: String,
        title: String,
        isAnonymous: Bool,
        allowMultipleChoice: Bool,
        startsAt: Date,
        endsAtExclusive: Date,
        options: [String]
    ) async throws -> String {
        voteCount += 1
        if persistVoteBeforeFailure {
            storedVote = NoticeVote(
                id: "vote", question: title,
                options: options.enumerated().map {
                    VoteOption(id: String($0.offset), title: $0.element, voteCount: "0")
                }, startDate: startsAt,
                endDate: endsAtExclusive, allowMultipleChoices: allowMultipleChoice,
                isAnonymous: isAnonymous, userVotedOptionIds: []
            )
        }
        if failVote {
            failVote = false
            throw Failure.injected
        }
        return "vote"
    }
    func addLink(noticeId: String, links: [String]) async throws -> NoticeItemModel {
        fatalError("Unexpected call")
    }
    func addImage(noticeId: String, imageIds: [String]) async throws -> NoticeItemModel {
        fatalError("Unexpected call")
    }
    func readNotice(noticeId: String) async throws { fatalError("Unexpected call") }
    func submitVoteResponse(noticeId: String, optionIds: [String]) async throws {
        fatalError("Unexpected call")
    }
    func updateVoteResponse(noticeId: String, optionIds: [String]) async throws {
        fatalError("Unexpected call")
    }
    func sendReminderToAllUnread(noticeId: String) async throws {}

    func sendReminder(noticeId: String, targetIds: [String]) async throws {
        fatalError("Unexpected call")
    }
    func updateNotice(
        noticeId: String,
        title: String,
        content: String
    ) async throws -> NoticeDetail {
        updateCount += 1
        return detail
    }
    func updateLinks(
        noticeId: String,
        links: [String]
    ) async throws -> NoticeDetail {
        if waitsForLinkUpdate { await withCheckedContinuation { linkUpdate = $0 } }
        if failLinks {
            failLinks = false
            throw Failure.injected
        }
        return detail
    }
    func updateImages(
        noticeId: String,
        imageIds: [String]
    ) async throws -> NoticeDetail {
        imageUpdates.append(imageIds)
        if failImages {
            failImages = false
            throw Failure.injected
        }
        return detail
    }
    func getAllNotices(request: NoticeListRequest) async throws -> NoticePage {
        fatalError("Unexpected call")
    }
    func getDetailNotice(noticeId: String) async throws -> NoticeDetail {
        detailFetchCount += 1
        if let detailError { throw detailError }
        return detail
    }
    func getReadStatics(noticeId: String) async throws -> NoticeReadStatics {
        fatalError("Unexpected call")
    }
    func getReadStatusList(
        noticeId: String,
        cursorId: String,
        filterType: String,
        organizationIds: [String],
        status: String
    ) async throws -> NoticeReadStatusPage { fatalError("Unexpected call") }
    func searchNotice(
        keyword: String,
        request: NoticeListRequest
    ) async throws -> NoticePage { fatalError("Unexpected call") }
    func deleteNotice(noticeId: String) async throws { fatalError("Unexpected call") }
    func deleteVote(noticeId: String) async throws { fatalError("Unexpected call") }
}

private struct EmptyEditorTargets: NoticeEditorTargetUseCaseProtocol {
    func fetchSelectableParts() async throws -> [NoticeSelectablePart] { [] }
    func fetchAllBranches() async throws -> [NoticeTargetOption] { [] }
    func fetchBranches(gisuId: String) async throws -> [NoticeTargetOption] { [] }
    func fetchBranchName(chapterId: String) async throws -> String { "" }
    func fetchAllSchools() async throws -> [NoticeTargetOption] { [] }
    func fetchSchools(gisuId: String) async throws -> [NoticeTargetOption] { [] }
    func fetchSchools(
        inChapterId chapterId: String, gisuId: String
    ) async throws -> [NoticeTargetOption] { [] }
}

@Suite("Notice editor write recovery", .timeLimit(.minutes(1)))
@MainActor
struct NoticeEditorWriteTests {
    private func makeEditor(_ useCase: WriteUseCase) -> NoticeEditorViewModel {
        let container = DIContainer()
        container.register(ChallengerGenRepositoryProtocol.self) { GenerationRepository() }
        container.register(NoticeUseCaseProtocol.self) { useCase }
        container.register(UserSessionManager.self) { UserSessionManager() }
        container.register(NoticeEditorTargetUseCaseProtocol.self) { EmptyEditorTargets() }
        let editor = NoticeEditorViewModel(
            container: container, memberRoleRaw: ManagementTeam.centralPresident.rawValue
        )
        editor.title = "title"
        editor.content = "body"
        return editor
    }

    @Test func successfulCreateInvalidatesPersistentList() async {
        let editor = makeEditor(WriteUseCase())
        await confirmation("서버 저장 후 목록 갱신", expectedCount: 1) { changed in
            let observer = NotificationCenter.default.addObserver(
                forName: .noticeContentDidChange, object: editor, queue: nil
            ) { _ in changed() }
            defer { NotificationCenter.default.removeObserver(observer) }

            await editor.createNewNotice()
            #expect(editor.createState.value?.id == "42")
        }
    }

    @Test func postingDoesNotRequireSeparateReadPermission() async {
        let useCase = WriteUseCase()
        useCase.detailError = NetworkError.requestFailed(statusCode: 403, data: nil)
        let editor = makeEditor(useCase)

        await editor.createNewNotice()

        #expect(editor.createState.value?.id == "42")
        #expect(useCase.createCount == 1)
        #expect(useCase.detailFetchCount == 0)
    }

    @Test func generationChangeDuringUploadDoesNotPostBroaderTarget() async {
        let useCase = WriteUseCase()
        let editor = makeEditor(useCase)
        editor.userGisuId = "3"
        editor.selectedCategory = .central
        editor.noticeImages = [NoticeImageItem(imageData: Data([1]), isLoading: false)]
        let submission = Task { await editor.createNewNotice() }
        while useCase.imageUpload == nil { await Task.yield() }
        editor.userGisuId = "4"
        useCase.imageUpload?.resume(returning: UUID().uuidString)
        await submission.value

        #expect(useCase.createCount == 0)
        #expect(editor.title == "title")
        #expect(editor.noticeImages.first?.fileId == nil)
    }

    @Test func partialPostNeverResumesInAnotherSession() async {
        let useCase = WriteUseCase()
        useCase.waitsForLinkUpdate = true
        let editor = makeEditor(useCase)
        editor.noticeLinks = [NoticeLinkItem(link: "https://example.com")]
        editor.noticeImages = [NoticeImageItem(isLoading: false, fileId: UUID().uuidString)]
        let submission = Task { await editor.createNewNotice() }
        while useCase.linkUpdate == nil { await Task.yield() }
        editor.container.resolve(UserSessionManager.self).reset()
        useCase.linkUpdate?.resume()
        await submission.value
        await editor.createNewNotice()

        #expect(useCase.createCount == 1)
        #expect(useCase.updateCount == 0)
        #expect(useCase.imageUpdates.isEmpty)
        #expect(editor.pendingCreatedNotice?.id == "42")
        #expect(!editor.canSubmit)
    }

    @Test func expandedOperatingRoleKeepsTargetGisuSeparateFromAuthorityGisu() {
        let editor = makeEditor(WriteUseCase())
        editor.memberRole = .centralOperatingTeamMember
        editor.userGisuId = "3"
        let activeRole = ProfileRole(
            id: "1", gisu: "12", gisuId: "8", roleType: .centralOperatingTeamMember,
            organizationType: .central, organizationId: nil
        )
        editor.applyChallengerWritePolicy(roles: [activeRole], expanded: false)
        #expect(!editor.availableCategories.contains(.all))
        #expect(editor.visibleSubCategories == [.part])
        editor.applyChallengerWritePolicy(roles: [activeRole], expanded: true)
        #expect(editor.visibleSubCategories == [.branch, .school, .part])

        editor.subCategorySelection.selectedSchool = NoticeTargetOption(id: "5", name: "학교")
        editor.subCategorySelection.selectedParts = [.mobileProductEngineer]
        let specific = editor.buildTargetInfo()
        #expect(specific.gisuId == "3" && specific.schoolId == "5" && specific.chapterId == nil)
        #expect(specific.parts == [.mobileProductEngineer])

        editor.selectCategory(.all)
        let all = editor.buildTargetInfo()
        #expect(all.gisuId == "0" && all.noticeTab == "CHALLENGER")
        #expect(all.schoolId == nil && all.chapterId == nil && all.parts == nil)
        #expect(editor.subCategorySelection == EditorSubCategorySelection())
    }

    @Test func educationRoleDoesNotExtendSeparateSchoolRole() {
        let editor = makeEditor(WriteUseCase())
        editor.memberRole = .centralEducationTeamMember
        editor.applyChallengerWritePolicy(roles: [
            ProfileRole(
                id: "1", gisu: "12", gisuId: "8", roleType: .centralEducationTeamMember,
                organizationType: .central, organizationId: nil
            ),
            ProfileRole(
                id: "2", gisu: "12", gisuId: "8", roleType: .schoolPresident,
                organizationType: .school, organizationId: "5"
            ),
        ], expanded: true)
        #expect(!editor.availableCategories.contains(.all))
        #expect(editor.availableCategories.contains(.school))
        #expect(editor.visibleSubCategories == [.part])

        editor.applyChallengerWritePolicy(roles: [], expanded: true)
        #expect(!editor.availableCategories.contains(.all))
        #expect(!editor.availableCategories.contains(.central))
    }

    @Test func deniedCreateKeepsDraftAndSelectedTarget() async {
        let useCase = WriteUseCase()
        useCase.createError = NetworkError.requestFailed(statusCode: 403, data: nil)
        let editor = makeEditor(useCase)
        editor.userGisuId = "3"
        editor.selectedCategory = .central
        editor.subCategorySelection.selectedParts = [.mobileProductEngineer]
        await editor.createNewNotice()

        #expect(useCase.createCount == 1)
        #expect(useCase.targetInfo?.gisuId == "3")
        #expect(useCase.targetInfo?.parts == [.mobileProductEngineer])
        #expect(editor.subCategorySelection.selectedParts == [.mobileProductEngineer])
        #expect(editor.title == "title" && editor.content == "body")
        #expect(editor.pendingCreatedNotice == nil)
    }

    @Test func partiallyCreatedNoticeAlsoInvalidatesPersistentList() async {
        let useCase = WriteUseCase()
        useCase.failLinks = true
        let editor = makeEditor(useCase)
        editor.noticeLinks = [NoticeLinkItem(link: "https://example.com")]
        await confirmation("일부 저장도 목록에 반영", expectedCount: 1) { changed in
            let observer = NotificationCenter.default.addObserver(
                forName: .noticeContentDidChange, object: editor, queue: nil
            ) { _ in changed() }
            defer { NotificationCenter.default.removeObserver(observer) }

            await editor.createNewNotice()
            #expect(editor.pendingCreatedNotice?.id == "42")
        }
    }

    @Test func linkFailureRetriesSameNoticeAndRetainsDraft() async {
        let useCase = WriteUseCase()
        useCase.failLinks = true
        let editor = makeEditor(useCase)
        editor.noticeLinks = [NoticeLinkItem(link: "https://example.com")]
        await editor.createNewNotice()
        #expect(editor.pendingCreatedNotice?.id == "42")
        #expect(editor.title == "title")
        await editor.createNewNotice()
        #expect(useCase.createCount == 1)
        #expect(editor.createState.value?.id == "42")
    }

    @Test func voteFailureRetriesSameNotice() async {
        let useCase = WriteUseCase()
        useCase.failVote = true
        let editor = makeEditor(useCase)
        editor.isVoteConfirmed = true
        editor.voteFormData.title = "vote"
        editor.voteFormData.options = [VoteOptionItem(text: "A"), VoteOptionItem(text: "B")]
        await editor.createNewNotice()
        #expect(editor.pendingCreatedNotice?.id == "42")
        #expect(!editor.isVoteReadOnly)
        await editor.createNewNotice()
        #expect(useCase.createCount == 1)
        #expect(useCase.voteCount == 2)
        #expect(!editor.isEditMode)
    }

    @Test func imageFailureRetriesSameNotice() async {
        let useCase = WriteUseCase()
        useCase.failImages = true
        let editor = makeEditor(useCase)
        let fileId = UUID().uuidString
        editor.noticeImages = [NoticeImageItem(isLoading: false, fileId: fileId)]
        await editor.createNewNotice()
        #expect(editor.pendingCreatedNotice?.id == "42")
        #expect(editor.isTargetLocked)
        #expect(!editor.isEditMode)
        await editor.createNewNotice()
        #expect(useCase.createCount == 1)
        #expect(useCase.imageUpdates == [[fileId], [fileId]])
    }

    @Test func acknowledgedVoteOnServerIsNotCreatedAgain() async {
        let useCase = WriteUseCase()
        useCase.failVote = true
        useCase.persistVoteBeforeFailure = true
        let editor = makeEditor(useCase)
        editor.isVoteConfirmed = true
        editor.voteFormData.title = "vote"
        editor.voteFormData.options = [VoteOptionItem(text: "A"), VoteOptionItem(text: "B")]
        await editor.createNewNotice()
        await editor.createNewNotice()
        #expect(useCase.createCount == 1)
        #expect(useCase.voteCount == 1)
        #expect(editor.createState.value?.id == "42")
    }

    @Test func changedDraftDoesNotSilentlyReplacePublishedVote() async {
        let useCase = WriteUseCase()
        useCase.failVote = true
        useCase.persistVoteBeforeFailure = true
        let editor = makeEditor(useCase)
        editor.isVoteConfirmed = true
        editor.voteFormData.title = "vote"
        editor.voteFormData.options = [VoteOptionItem(text: "A"), VoteOptionItem(text: "B")]
        await editor.createNewNotice()
        editor.voteFormData.title = "changed"
        await editor.createNewNotice()
        #expect(useCase.createCount == 1)
        #expect(useCase.voteCount == 1)
        #expect(editor.createState.value == nil)
        #expect(editor.isVoteReadOnly)
        #expect(editor.voteFormData.title == "changed")
    }

    @Test func repeatedPhotoSelectionStopsAtTen() async {
        let editor = makeEditor(WriteUseCase())
        let image = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
        await editor.didLoadImages(images: Array(repeating: image, count: 9))
        await editor.didLoadImages(images: Array(repeating: image, count: 3))
        #expect(editor.noticeImages.count == 10)
    }

    @Test func replacementKeepsFileUUIDOrder() async throws {
        let editor = makeEditor(WriteUseCase())
        let ids = [UUID().uuidString, UUID().uuidString]
        editor.noticeImages = ids.map { NoticeImageItem(isLoading: false, fileId: $0) }
        let resolved = try await editor.resolveImageIdsForUpdate(noticeId: "42")
        #expect(resolved == ids)
    }

    @Test func rejectsExcessImagesBeforeCreatingNotice() async {
        let useCase = WriteUseCase()
        let editor = makeEditor(useCase)
        editor.noticeImages = (0..<11).map { _ in
            NoticeImageItem(isLoading: false, fileId: UUID().uuidString)
        }
        await editor.createNewNotice()
        #expect(useCase.createCount == 0)
        #expect(editor.noticeImages.count == 11)
    }

    @Test func unresolvedRemoteImageStopsReplacement() async {
        let useCase = WriteUseCase()
        let editor = makeEditor(useCase)
        editor.noticeImages = [
            NoticeImageItem(imageURL: "https://example.com/a", isLoading: false)
        ]
        do {
            _ = try await editor.resolveImageIdsForUpdate(noticeId: "42")
            Issue.record("Expected unresolved image to fail")
        } catch {
            #expect(useCase.imageUpdates.isEmpty)
        }
    }
}
