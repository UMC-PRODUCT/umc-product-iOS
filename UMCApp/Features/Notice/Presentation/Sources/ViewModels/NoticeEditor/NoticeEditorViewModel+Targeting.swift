//
//  NoticeEditorViewModel+Targeting.swift
//  NoticePresentation
//
//  Created by 이예지 on 6/1/26.
//

import CoreDomain
import Foundation
import UIKit
import UMCFoundation
import NoticeDomain

extension NoticeEditorViewModel {

    // MARK: - Public State

    /// 현재 권한 기준으로 노출 가능한 서브카테고리 목록입니다.
    public var visibleSubCategories: [EditorSubCategory] {
        Self.allowedSubCategories(
            for: selectedCategory,
            memberRole: challengerRole(for: selectedCategory),
            allowsCentralOrganizationTargets: allowsCentralOrganizationTargets
        )
    }

    var hasValidCreationTarget: Bool {
        guard availableCategories.contains(selectedCategory) else { return false }
        switch selectedCategory {
        case .all:
            return true
        case .branch:
            return resolvedGisuIdValue > 0 && (Int(challengerChapterID ?? "") ?? 0) > 0
        case .school:
            return resolvedGisuIdValue > 0 && subCategorySelection.selectedSchool != nil
        case .central, .part, .management:
            return resolvedGisuIdValue > 0
        }
    }

    var challengerChapterID: String? {
        guard let activeWriteRoles else { return userChapterId }
        return activeWriteRoles.first {
            $0.roleType == .chapterPresident && $0.organizationType == .chapter
        }?.organizationId
    }

    private var challengerSchoolIDs: Set<String> {
        guard let activeWriteRoles else { return [String(schoolId)] }
        return Set(activeWriteRoles.compactMap { role in
            guard role.organizationType == .school,
                  Self.challengerCategories(for: role.roleType).contains(.school) else {
                return nil
            }
            return role.organizationId
        })
    }

    private var allowsCentralOrganizationTargets: Bool {
        isExpandedWritePolicyEnabled && activeWriteRoles?.contains {
            Self.canWriteAcrossOrganizations($0.roleType)
        } == true
    }

    private func challengerRole(for category: EditorMainCategory) -> ManagementTeam? {
        guard let activeWriteRoles, memberRole != .superAdmin else { return memberRole }
        return activeWriteRoles.map(\.roleType).filter {
            Self.challengerCategories(for: $0).contains(category)
        }.max()
    }


    public var shouldShowTargetExclusivityHint: Bool {
        visibleSubCategories.contains(.branch) && visibleSubCategories.contains(.school)
    }

    // MARK: - Public Action

    /// 조직 타입 기준으로 메인 카테고리 목록을 갱신합니다.
    public func applyOrganizationType(_ organizationTypeRawValue: String) {
        organizationType = OrganizationType(rawValue: organizationTypeRawValue)
        // 메뉴/권한 정책은 memberRole 기준으로만 관리합니다.
    }

    /// 멤버 역할 기준으로 메인 카테고리/서브카테고리 정책을 갱신합니다.
    public func applyMemberRole(_ memberRoleRawValue: String) {
        let role = ManagementTeam(rawValue: memberRoleRawValue)
        guard memberRole != role else { return }
        memberRole = role
        applyEditorPolicyAndReloadTargets()
    }

    /// 뷰에서 사용자 컨텍스트(AppStorage)를 전달받아 반영합니다.
    public func updateUserContext(gisuId: String, chapterId: String) {
        if userGisuId != gisuId || userChapterId != chapterId {
            resetTargetSelection()
        }
        userGisuId = gisuId
        userChapterId = chapterId
        refreshSelectedGenerationValue()
        reloadTargetOptions()
    }

    /// View 계층의 ErrorHandler를 바인딩합니다.
    public func updateErrorHandler(_ handler: ErrorHandler) {
        errorHandler = handler
    }

    @MainActor
    public func loadPartOptions() async {
        partOptionsState = .loading
        do {
            partOptionsState = .loaded(try await targetUseCase.fetchSelectableParts())
        } catch let error as DomainError {
            partOptionsState = .failed(.domain(error))
        } catch let error as NetworkError {
            partOptionsState = .failed(.network(error))
        } catch let error as RepositoryError {
            partOptionsState = .failed(.repository(error))
        } catch {
            partOptionsState = .failed(.unknown(message: error.localizedDescription))
        }
    }

    /// 현재 메인 카테고리에 맞는 타겟 목록을 조회합니다.
    @MainActor
    public func loadTargetOptions() async {
        let revision = targetOptionsRevision
        let category = selectedCategory
        let gisuId = resolvedGisuId
        let hasGisu = resolvedGisuIdValue > 0
        let allowsOrganizations = allowsCentralOrganizationTargets
        let schoolIDs = challengerSchoolIDs
        targetOptionsState = .loading

        do {
            let options: (branches: [NoticeTargetOption], schools: [NoticeTargetOption])
            switch category {
            case .central where allowsOrganizations && hasGisu:
                async let branches = targetUseCase.fetchBranches(gisuId: gisuId)
                async let schools = targetUseCase.fetchSchools(gisuId: gisuId)
                options = try await (branches, schools)
            case .school where hasGisu:
                let schools = try await targetUseCase.fetchSchools(gisuId: gisuId)
                options = ([], schools.filter { schoolIDs.contains($0.id) })
            default:
                options = ([], [])
            }
            guard revision == targetOptionsRevision, !Task.isCancelled else { return }
            branchOptions = options.branches
            schoolOptions = options.schools
            if category == .school, options.schools.count == 1,
               subCategorySelection.selectedSchool == nil {
                subCategorySelection.selectedSchool = options.schools.first
                subCategorySelection.selectedSubCategories.insert(.school)
            }
            targetOptionsState = .loaded(true)
        } catch {
            guard revision == targetOptionsRevision, !Task.isCancelled else { return }
            if let domainError = error as? DomainError {
                targetOptionsState = .failed(.domain(domainError))
            } else {
                targetOptionsState = .failed(AppError.from(error))
            }
            handleError(error, action: "loadTargetOptions")
        }

        normalizeSelectionForCurrentCategory()
    }

    public func selectCategory(_ category: EditorMainCategory) {
        guard availableCategories.contains(category), category != selectedCategory else { return }
        selectedCategory = category
        resetTargetSelection()
        reloadTargetOptions()
    }

    @MainActor
    func loadChallengerWritePolicy() async {
        guard !isEditMode else { return }
        writeContextRevision += 1
        let revision = writeContextRevision
        let session = currentCreationSession
        let repository = container.resolveIfRegistered(ActiveMemberRolesRepository.self)
        let policy = container.resolveIfRegistered(NoticeEditorPolicyAvailability.self)
        async let roles = try? repository?.fetchActiveMemberRoles()
        async let expanded = policy?.isExpandedWritePolicyEnabled() ?? false
        let (activeRoles, isExpanded) = await (roles, expanded)
        guard revision == writeContextRevision, session == currentCreationSession,
              !Task.isCancelled else { return }
        applyChallengerWritePolicy(roles: activeRoles, expanded: isExpanded)
    }

    func applyChallengerWritePolicy(roles: [ProfileRole]?, expanded: Bool) {
        if activeWriteRoles != roles || isExpandedWritePolicyEnabled != expanded {
            resetTargetSelection()
        }
        activeWriteRoles = roles
        isExpandedWritePolicyEnabled = expanded
        applyEditorPolicyAndReloadTargets()
    }

    func resetChallengerWritePolicy() {
        guard !isTargetLocked else { return }
        writeContextRevision += 1
        resetTargetSelection()
        applyChallengerWritePolicy(roles: nil, expanded: false)
    }

    /// 서브카테고리 토글
    public func toggleSubCategory(_ subCategory: EditorSubCategory) {
        guard visibleSubCategories.contains(subCategory) else { return }

        if subCategorySelection.selectedSubCategories.contains(subCategory) {
            subCategorySelection.selectedSubCategories.remove(subCategory)
            clearFilterForSubCategory(subCategory)
        } else {
            subCategorySelection.selectedSubCategories.insert(subCategory)
        }

        normalizeSelectionForCurrentCategory()
    }

    /// 지부 선택 토글
    public func toggleBranch(_ branch: NoticeTargetOption) {
        guard visibleSubCategories.contains(.branch) else { return }

        if subCategorySelection.selectedBranch == branch {
            subCategorySelection.selectedBranch = nil
            subCategorySelection.selectedSubCategories.remove(.branch)
        } else {
            subCategorySelection.selectedBranch = branch
            subCategorySelection.selectedSchool = nil
            subCategorySelection.selectedSubCategories.remove(.school)
            subCategorySelection.selectedSubCategories.insert(.branch)
        }

        normalizeSelectionForCurrentCategory()
    }

    /// 학교 선택 토글
    public func toggleSchool(_ school: NoticeTargetOption) {
        guard visibleSubCategories.contains(.school) else { return }

        if subCategorySelection.selectedSchool == school {
            subCategorySelection.selectedSchool = nil
            subCategorySelection.selectedSubCategories.remove(.school)
        } else {
            subCategorySelection.selectedSchool = school
            subCategorySelection.selectedBranch = nil
            subCategorySelection.selectedSubCategories.remove(.branch)
            subCategorySelection.selectedSubCategories.insert(.school)
        }

        normalizeSelectionForCurrentCategory()
    }

    /// 파트 선택 토글
    public func togglePart(_ part: UMCPartType) {
        guard visibleSubCategories.contains(.part) else { return }

        if subCategorySelection.selectedParts.contains(part) {
            subCategorySelection.selectedParts.remove(part)
        } else {
            subCategorySelection.selectedParts.insert(part)
        }

        if subCategorySelection.selectedParts.isEmpty {
            subCategorySelection.selectedSubCategories.remove(.part)
        } else {
            subCategorySelection.selectedSubCategories.insert(.part)
        }

        normalizeSelectionForCurrentCategory()
    }

    public func isSubCategorySelected(_ subCategory: EditorSubCategory) -> Bool {
        subCategorySelection.selectedSubCategories.contains(subCategory)
    }

    /// 게시판 분류 칩의 시각적 선택 상태를 반환합니다.
    public func isSubCategoryHighlighted(_ subCategory: EditorSubCategory) -> Bool {
        switch subCategory {
        case .all:
            return false
        case .branch:
            return subCategorySelection.selectedBranch != nil
        case .school:
            return subCategorySelection.selectedSchool != nil
        case .part:
            return !subCategorySelection.selectedParts.isEmpty
        }
    }

    public func isBranchSelected(_ branch: NoticeTargetOption) -> Bool {
        subCategorySelection.selectedBranch == branch
    }

    public func isSchoolSelected(_ school: NoticeTargetOption) -> Bool {
        subCategorySelection.selectedSchool == school
    }

    public func isPartSelected(_ part: UMCPartType) -> Bool {
        subCategorySelection.selectedParts.contains(part)
    }

    /// 필터형 서브카테고리(지부/학교/파트)를 탭했을 때 선택 상태를 보장합니다.
    public func selectSubCategoryIfNeeded(_ subCategory: EditorSubCategory) {
        guard subCategory.hasFilter else { return }
        guard visibleSubCategories.contains(subCategory) else { return }

        if !subCategorySelection.selectedSubCategories.contains(subCategory) {
            subCategorySelection.selectedSubCategories.remove(.all)
            subCategorySelection.selectedSubCategories.insert(subCategory)
        }
        normalizeSelectionForCurrentCategory()
    }

    /// 서브카테고리에 맞는 타겟 선택 시트를 엽니다.
    public func openSheet(for subCategory: EditorSubCategory) {
        guard subCategory.hasFilter else { return }
        guard visibleSubCategories.contains(subCategory) else { return }

        Task { @MainActor in
            await loadTargetOptions()
        }

        switch subCategory {
        case .branch:
            activeSheetType = .branch
        case .school:
            activeSheetType = .school
        case .part:
            activeSheetType = .part
        default:
            break
        }
    }

    // MARK: - Edit Bootstrap

    /// 수정할 공지 데이터를 에디터 상태로 로드합니다.
    public func loadNoticeForEdit(_ notice: NoticeDetail) {
        title = notice.title
        content = notice.content
        richAttributedContent = MarkdownSerializer.deserialize(
            notice.content,
            baseFont: UIFont(name: "Pretendard-Regular", size: 16) ?? UIFont.preferredFont(forTextStyle: .body)
        )
        originalTitle = notice.title
        originalContent = notice.content

        noticeLinks = notice.links.map { NoticeLinkItem(link: $0) }
        originalLinks = notice.links
        let imagesFromMeta = notice.imageItems
            .filter { !$0.id.isEmpty }
            .map {
                NoticeImageItem(
                    imageData: nil,
                    imageURL: $0.url,
                    uploadFileName: nil,
                    isLoading: false,
                    fileId: $0.fileId
                )
            }
        let imagesFromURLs = notice.images.map {
            NoticeImageItem(
                imageData: nil,
                imageURL: $0,
                uploadFileName: nil,
                isLoading: false,
                fileId: nil
            )
        }

        noticeImages = imagesFromMeta.isEmpty ? imagesFromURLs : imagesFromMeta
        originalImageIds = imagesFromMeta.compactMap(\.fileId)
        originalImageURLs = notice.images

        if let vote = notice.vote {
            let loadedVoteForm = VoteFormData(
                title: vote.question,
                options: vote.options.map { VoteOptionItem(text: $0.title) },
                isAnonymous: vote.isAnonymous,
                allowMultipleSelection: vote.allowMultipleChoices,
                startDate: vote.startDate,
                endDate: vote.endDate
            )
            voteFormData = loadedVoteForm
            isVoteConfirmed = true
            initialVoteSnapshot = makeVoteSnapshot(from: loadedVoteForm)
        } else {
            initialVoteSnapshot = nil
            isVoteConfirmed = false
        }
    }

    // MARK: - Helper

    /// 조직 타입/역할에 따라 사용 가능한 메인 카테고리 목록을 반환합니다.
    ///
    /// 서버 권한 보고서 기준으로 각 역할이 실제로 작성 가능한 패턴만 노출합니다.
    public static func availableCategories(
        for _: OrganizationType?,
        memberRole: ManagementTeam?
    ) -> [EditorMainCategory] {
        challengerCategories(for: memberRole) + staffCategories(for: memberRole)
    }

    private static func challengerCategories(for role: ManagementTeam?) -> [EditorMainCategory] {
        switch role {
        case .superAdmin, .centralPresident, .centralVicePresident: [.all, .central]
        case .centralOperatingTeamMember, .centralEducationTeamMember: [.central]
        case .chapterPresident: [.branch]
        case .schoolPresident, .schoolVicePresident, .schoolPartLeader: [.school]
        case .schoolEtcAdmin, .challenger, nil: []
        }
    }

    private static func staffCategories(for role: ManagementTeam?) -> [EditorMainCategory] {
        guard let role else { return [] }
        var categories: [EditorMainCategory] = []
        if role.canWriteCentralAllNotice { categories.append(.management(.centralAll)) }
        if role.canWriteSchoolCoreNotice { categories.append(.management(.schoolCore)) }
        if role.canWriteSchoolPartLeaderNotice {
            categories.append(.management(.schoolPartLeader))
        }
        return categories
    }

    private static func canWriteAcrossOrganizations(_ role: ManagementTeam) -> Bool {
        switch role {
        case .superAdmin, .centralPresident, .centralVicePresident, .centralOperatingTeamMember:
            true
        default:
            false
        }
    }

    /// 레거시 시그니처 유지용 래퍼입니다.
    public static func availableCategories(for organizationType: OrganizationType?) -> [EditorMainCategory] {
        availableCategories(for: organizationType, memberRole: nil)
    }

    /// 해당 서브카테고리의 필터 선택 상태를 초기화합니다.
    public func clearFilterForSubCategory(_ subCategory: EditorSubCategory) {
        switch subCategory {
        case .branch:
            subCategorySelection.selectedBranch = nil
        case .school:
            subCategorySelection.selectedSchool = nil
        case .part:
            subCategorySelection.selectedParts = []
        default:
            break
        }
    }

}

// MARK: - Private Policy
private extension NoticeEditorViewModel {

    /// 메인 카테고리와 역할 조합에 따라 노출 가능한 서브카테고리를 반환합니다.
    ///
    /// 서버 권한 보고서 정렬:
    /// - `.all`: ALL_GISU_ALL_TARGET 패턴 — 서브 타겟 없음
    /// - `.school`: SCHOOL_CORE는 학교 단위, SCHOOL_PART_LEADER는 파트 지정 필요
    static func allowedSubCategories(
        for category: EditorMainCategory,
        memberRole: ManagementTeam?,
        allowsCentralOrganizationTargets: Bool
    ) -> [EditorSubCategory] {
        switch category {
        case .all:
            return []
        case .central:
            return allowsCentralOrganizationTargets ? [.branch, .school, .part] : [.part]
        case .branch:
            return [.all, .part]
        case .school:
            if memberRole == .schoolPartLeader {
                return [.school, .part]
            }
            return [.school]
        case .part:
            return []
        case .management(let scenario):
            switch scenario {
            case .centralAll, .schoolCore: return []
            case .schoolPartLeader: return [.part]
            }
        }
    }

    /// 역할 변경 시 에디터 정책(카테고리/서브카테고리)을 재적용하고 타겟 옵션을 다시 로드합니다.
    func applyEditorPolicyAndReloadTargets() {
        guard !isTargetLocked else { return }
        var categories = Self.challengerCategories(for: memberRole)
        if let activeWriteRoles, memberRole != .superAdmin {
            let ownedCategories = activeWriteRoles.flatMap {
                Self.challengerCategories(for: $0.roleType)
            }
            categories = [.all, .central, .branch, .school].filter(ownedCategories.contains)
            if allowsCentralOrganizationTargets, !categories.contains(.all) {
                categories.insert(.all, at: 0)
            }
        }
        categories += Self.staffCategories(for: memberRole)
        availableCategories = categories

        if !categories.contains(selectedCategory) {
            selectedCategory = categories.first ?? .central
        }

        normalizeSelectionForCurrentCategory()
        reloadTargetOptions()
    }

    func resetTargetSelection() {
        subCategorySelection = EditorSubCategorySelection()
        branchOptions = []
        schoolOptions = []
        activeSheetType = nil
    }

    func reloadTargetOptions() {
        guard !isTargetLocked else { return }
        targetOptionsRevision += 1
        Task { @MainActor in await loadTargetOptions() }
    }

    func normalizeSelectionForCurrentCategory() {
        let allowed = Set(visibleSubCategories)
        subCategorySelection.selectedSubCategories = subCategorySelection
            .selectedSubCategories
            .filter { allowed.contains($0) }

        if !allowed.contains(.branch) {
            subCategorySelection.selectedBranch = nil
        }
        if !allowed.contains(.school) {
            subCategorySelection.selectedSchool = nil
        }
        if !allowed.contains(.part) {
            subCategorySelection.selectedParts = []
        }

        // 지부/학교 동시 지정 방지
        if subCategorySelection.selectedBranch != nil && subCategorySelection.selectedSchool != nil {
            subCategorySelection.selectedSchool = nil
            subCategorySelection.selectedSubCategories.remove(.school)
        }

        // 더 이상 숨겨진 "전체" 기본값을 사용하지 않습니다.
        if allowed.isEmpty {
            subCategorySelection.selectedSubCategories = []
            subCategorySelection.selectedBranch = nil
            subCategorySelection.selectedSchool = nil
            subCategorySelection.selectedParts = []
        } else if subCategorySelection.selectedSubCategories.contains(.all) {
            subCategorySelection.selectedSubCategories.remove(.all)
        }

        // 기수 미선택 시 금지 조합 방지
        if resolvedGisuIdValue <= 0 && !subCategorySelection.selectedParts.isEmpty {
            subCategorySelection.selectedParts = []
            subCategorySelection.selectedSubCategories.remove(.part)
        }

        // 옵션 목록에서 제거된 항목 정리
        if let selectedBranch = subCategorySelection.selectedBranch,
           !branchOptions.contains(selectedBranch) {
            subCategorySelection.selectedBranch = nil
            subCategorySelection.selectedSubCategories.remove(.branch)
        }

        if let selectedSchool = subCategorySelection.selectedSchool,
           !schoolOptions.contains(selectedSchool) {
            subCategorySelection.selectedSchool = nil
            subCategorySelection.selectedSubCategories.remove(.school)
        }
    }
}
