//
//  CommunityThreadRoomView.swift
//  CommunityPresentation
//
//  Created by euijjang97 on 8/12/26.
//

import SwiftUI
import ActivityPresentation
import CommunityDomain
import CoreDesignSystem
import CoreDI
import CoreDomain
import CoreRouting
import CoreUIComponents
import UMCFoundation

// MARK: - Constants

fileprivate enum Constants {
    /// 이 거리 안쪽이면 "최하단을 보고 있다" 로 본다. 버블 한 줄 높이쯤이라 마지막 메시지가
    /// 화면에 들어온 시점과 대체로 일치한다.
    static let bottomProximity: CGFloat = 44
    static let headerLineSpacing: CGFloat = 2
    static let loadFailureTitle = "대화를 불러오지 못했어요"
    static let emptyTitle = "아직 대화가 없어요"
    static let emptyDescription = "첫 메시지를 보내 대화를 시작해 보세요."
    static let readOnlyNotice = "초대를 받으면 대화에 참여할 수 있어요"
    static let readOnlyRefreshLabel = "새 메시지 불러오기"
    /// HIG 최소 탭 타깃.
    static let minimumTapTarget: CGFloat = 44
    static let newMessagePillIconSize: CGFloat = 12
    static let newMessagePillBottomPadding: CGFloat = 12
}

/// 스레드 채팅방.
///
/// 진입 시 최하단에서 시작하고 위로 당기면 `before` 커서로 이전 페이지를 붙인다.
/// 새 메시지가 도착하면 맨 아래로 따라 내려간다.
struct CommunityThreadRoomView: View {

    // MARK: - Property

    @State private var viewModel: CommunityThreadRoomViewModel
    @State private var inviteViewModel: ThreadInviteViewModel

    /// 방 안에서 바꾼 고정·알림을 리스트 행에 반영한다. 두 값은 실시간 이벤트가 없어
    /// (`thread.updated` 는 제목·설명 계열만 싣는다) 이 통로가 유일한 동기화 수단이다.
    private let onThreadToggled: (CommunityThread) -> Void

    /// 나가기·삭제로 스레드가 목록에서 빠졌음을 알린다.
    private let onThreadRemoved: (String) -> Void

    /// 강퇴됐음을 알린다. 리스트가 서버에 강퇴 확인을 보내고 목록을 다시 받는다 (#1682).
    private let onThreadKicked: (String) -> Void

    @Environment(\.di) private var container
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeDetailRoot) private var closeDetailRoot
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(PathStore.self) private var pathStore

    @Environment(\.foregroundThreadStore) private var foregroundThreadStore
    @State private var visibilityOwner = UUID()
    @State private var isRoomAppeared = false
    @State private var roomDepth: Int?
    @State private var isInviteSheetPresented = false

    /// 액션 오버레이가 겨냥한 메시지. 메시지 값을 통째로 들고 있으면 삭제·갱신된 뒤 stale 해지므로
    /// id 만 두고 매번 목록에서 되찾는다.
    @State private var actionTargetID: String?
    @State private var profileTarget: ThreadMessage?

    /// `+` 로 연 전체 이모지 피커의 대상. 반응은 id 로 목록에서 다시 찾으므로 값이 stale 해도 된다.
    @State private var emojiPickerTarget: ThreadMessage?

    /// 오버레이를 닫은 뒤 VoiceOver 포커스를 원래 말풍선으로 돌려보낸다.
    @AccessibilityFocusState private var focusedMessageID: String?

    /// 입력창 포커스. 롱프레스 메뉴를 열 때 키보드를 내리는 데 쓴다 (#1684).
    @FocusState private var isComposerFocused: Bool

    /// 최하단 근처를 보고 있는지. `defaultScrollAnchor(.bottom)` 으로 진입 직후는 항상 최하단이고,
    /// 스크롤이 일어나기 전에는 geometry 콜백이 오지 않으므로 초기값이 곧 실제 상태다.
    @State private var isNearBottom = true

    private let onComposerChange: (Bool) -> Void
    private let initialNavigationTitle: String

    // MARK: - Init

    init(
        viewModel: CommunityThreadRoomViewModel,
        inviteViewModel: ThreadInviteViewModel,
        onThreadToggled: @escaping (CommunityThread) -> Void,
        onThreadRemoved: @escaping (String) -> Void,
        onThreadKicked: @escaping (String) -> Void,
        onComposerChange: @escaping (Bool) -> Void = { _ in },
        initialNavigationTitle: String = ""
    ) {
        _viewModel = State(initialValue: viewModel)
        _inviteViewModel = State(initialValue: inviteViewModel)
        self.onThreadToggled = onThreadToggled
        self.onThreadRemoved = onThreadRemoved
        self.onThreadKicked = onThreadKicked
        self.onComposerChange = onComposerChange
        self.initialNavigationTitle = initialNavigationTitle
    }

    // MARK: - Body

    var body: some View {
        Group {
            if let notice = viewModel.ejectionNotice {
                ThreadEjectedView(message: notice) { viewModel.acknowledgeEjection() }
            } else {
                room
            }
        }
        // `.ignoresSafeArea()` 를 GeometryReader 에 걸어야 딤이 네비게이션 바 뒤까지 덮고,
        // `proxy[anchor]` 도 같은 전체 화면 좌표계로 풀린다.
        .overlayPreferenceValue(MessageActionAnchorKey.self) { anchor in
            GeometryReader { proxy in
                if let message = actionTargetMessage, let anchor {
                    MessageActionOverlay(
                        bubbleFrame: proxy[anchor],
                        containerSize: proxy.size,
                        isMine: viewModel.isMine(message),
                        actions: MessageAction.items(
                            deliveryState: message.deliveryState,
                            canReport: viewModel.canReport(message),
                            canDelete: viewModel.canDelete(message),
                            canEdit: viewModel.canEdit(message),
                            canBlock: viewModel.canBlock(message),
                            isBlocked: message.isSenderBlocked,
                            canInteract: viewModel.canWrite
                        ),
                        onReact: { emoji in
                            dismissActions()
                            Task { await viewModel.toggleReaction(message, emoji: emoji) }
                        },
                        onMoreEmoji: {
                            dismissActions()
                            emojiPickerTarget = message
                        },
                        onAction: { perform($0, on: message) },
                        onDismiss: { dismissActions() }
                    )
                }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            onComposerChange(hasComposerChanges)
            AppAnalytics.track("screen_view", parameters: [
                "screen_name": "community_thread",
                "screen_class": "CommunityThreadRoomView"
            ])
        }
        .onChange(of: hasComposerChanges, initial: true) { _, hasChanges in
            onComposerChange(hasChanges)
        }
        .background {
            Color.Surface.content
                .ignoresSafeArea()
        }
        .navigationTitle(viewModel.header.value?.title ?? initialNavigationTitle)
        .navigationSubtitle(horizontalSizeClass == .regular ? threadSubtitle : "")
        // 대화는 메시지 목록과 입력창이 세로를 꽉 채워야 한다. 탭바가 남아 있으면 컴포저가
        // 그만큼 위로 밀리고 읽히는 메시지가 줄어든다 (#1312).
        .toolbarVisibility(horizontalSizeClass == .regular ? .visible : .hidden, for: .tabBar)
        .navigationBarTitleDisplayMode(.inline)
        // 참여 종료 화면의 이탈 경로는 화면 안의 버튼 하나뿐이다 (시안 #31).
        .navigationBarBackButtonHidden(viewModel.ejectionNotice != nil)
        .onChange(of: viewModel.shouldDismiss) { _, shouldDismiss in
            guard shouldDismiss else { return }
            closeDetailRoot(or: dismiss)
        }
        // 참여 종료 화면이 뜨는 순간 알린다 — 안내를 읽는 동안 리스트가 확인을 보내고 목록을 다시
        // 받아, 돌아왔을 때는 이미 빠져 있다. 이 화면을 나가는 길이 확인 버튼 하나라, 뜬 시점에 이미
        // 강퇴 안내를 본 것으로 친다 (#1682).
        .onChange(of: viewModel.isKicked) { _, isKicked in
            guard isKicked else { return }
            onThreadKicked(viewModel.threadId)
        }
        // 나가기·삭제가 확정되면 리스트 행까지 지우고 루트로 되돌린다. `dismiss()` 로 한 단계만
        // 접으면 참여자 목록을 거쳐 들어온 경우 이미 나온 스레드의 화면이 그대로 남는다.
        .onChange(of: viewModel.didLeave) { _, didLeave in
            guard didLeave else { return }
            onThreadRemoved(viewModel.threadId)
            pathStore.popToRoot(.community)
        }
    }

    private var hasComposerChanges: Bool {
        !viewModel.draft.isEmpty || viewModel.replyTarget != nil || viewModel.editTarget != nil
    }

    // MARK: - View Component

    /// 채팅방 본체. 참여가 끝나면 통째로 걷히고, 함께 걸린 `.task` 도 그때 취소된다 —
    /// 이미 나온 방의 실시간 구독과 읽음 워터마크를 계속 돌릴 이유가 없다.
    private var room: some View {
        VStack(spacing: 0) {
            // 리스트 위에 얹지 않고 위로 밀어낸다. 오버레이로 띄우면 정작 읽으러 온 첫 버블을 가린다.
            if viewModel.isSummaryBannerVisible {
                ThreadSummaryBanner(
                    unreadCount: viewModel.entryUnreadCount,
                    onTap: { viewModel.isSummarySheetPresented = true }
                )
                .transition(.opacity)
            }

            content
        }
        // 입력 카드가 glass 라 뒤로 메시지가 흘러야 떠 있는 카드로 보인다. VStack 아래에 두면
        // 비치는 게 없다. 스크롤 뷰는 바 높이만큼 콘텐츠 인셋을 받아 마지막 말풍선이 카드에
        // 가리지 않고, 바 뒤로는 스크롤 가장자리 효과가 깔린다.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                if let notice = viewModel.composerValidationMessage {
                    noticeCapsule(notice)
                }
                if let notice = viewModel.sendCooldownNotice {
                    noticeCapsule(notice)
                }

                // 신고 접수·중복 안내. 확인을 누를 것이 없어 Alert 대신 쿨다운 안내와 같은 자리에
                // 잠깐 띄운다.
                if let notice = viewModel.reportNotice {
                    noticeCapsule(notice)
                }

                // 로딩 중에도 자리를 지킨다. 헤더가 온 뒤에 컴포저가 나타나면 하단 인셋이 그
                // 높이만큼 늦게 붙어 뼈대가 한 번 더 움직인다 — 비활성으로 그려 두면 인셋이
                // 처음부터 같다. 실패는 다르다: 보낼 방을 모르고 재시도 뷰가 화면을 채우므로
                // 입력창을 그리지 않는다. 비참여자는 쓸 수 없으니 입력창 자리에 안내를 둔다 (#1432).
                if viewModel.header.value?.isJoined == false {
                    readOnlyBar
                } else if viewModel.header.error == nil {
                    MessageComposer(
                        text: $viewModel.draft,
                        isFocused: $isComposerFocused,
                        canSend: viewModel.canSend,
                        replyTarget: viewModel.replyTarget,
                        editingSnippet: viewModel.editTarget?.content,
                        mentionCandidates: viewModel.mentionCandidates,
                        onSend: { Task { await viewModel.send() } },
                        onCancelReply: { viewModel.cancelReply() },
                        onCancelEdit: { viewModel.cancelEdit() },
                        onSelectMention: { viewModel.selectMention($0) },
                        canAttachImage: viewModel.canAttachImage,
                        onPickImages: { items in Task { await viewModel.sendImages(items) } }
                    )
                    // 헤더가 오기 전에는 어느 방으로 보낼지 모른다. `.disabled` 는 높이를
                    // 건드리지 않으므로 자리는 그대로 두고 손댈 수만 없게 막는다.
                    .disabled(viewModel.header.value == nil)
                    // 초안이 바뀔 때마다 `@` 토큰을 다시 판정한다. `TextField` 는 커서를
                    // 넘겨주지 않으므로 텍스트 변화가 유일한 신호다.
                    .onChange(of: viewModel.draft) { _, _ in viewModel.draftDidChange() }
                }
            }
            .adaptiveReadableWidth()
        }
        .animation(.default, value: viewModel.sendCooldownNotice)
        .animation(.default, value: viewModel.reportNotice)
        .animation(.default, value: viewModel.isSummaryBannerVisible)
        // 헤더가 오기 전에는 principal 아이템 자체를 만들지 않는다. 내용이 빈 principal 은
        // titleView 를 차지한 채로 비어 있어서, 라우팅이 걸어 둔 `navigationTitle` 까지 가린다.
        .toolbar {
            if horizontalSizeClass != .regular, let thread = viewModel.header.value {
                ToolbarItem(placement: .principal) { navigationHeader(thread) }
            }
            // 헤더가 있어야 역할·고정·알림·공유 링크를 안다. 그전에는 빈 메뉴만 열린다.
            if viewModel.header.value != nil {
                ToolbarItem(placement: .topBarTrailing) { threadMenu }
            }
        }
        .onAppear {
            roomDepth = pathStore.depth(of: .community)
            isRoomAppeared = true
            updateForegroundThread()
        }
        .onDisappear {
            isRoomAppeared = false
            foregroundThreadStore?.hide(owner: visibilityOwner)
        }
        .onChange(of: isThreadVisible) { _, _ in updateForegroundThread() }
        .task { await viewModel.load() }
        .onChange(of: viewModel.blockState.revision) { _, _ in
            viewModel.cancelReply()
            viewModel.dismissSummary()
            dismissActions()
            Task { await viewModel.load() }
        }
        .sheet(item: $profileTarget) { message in
            if let store = viewModel.blockStore {
                MemberSafetyProfileView(
                    memberId: message.senderId,
                    name: message.senderName,
                    currentMemberId: viewModel.currentMemberId,
                    store: store,
                    reportUseCase: container.resolve(ReportMemberUseCaseProtocol.self)
                ) {
                    ThreadMemberProfileContent(
                        memberId: message.senderId,
                        name: message.senderName,
                        useCase: container.resolve(ThreadMemberProfileUseCaseProtocol.self)
                    )
                }
            }
        }
        .task { await viewModel.observeRealtime() }
        .task(id: isThreadVisible) {
            guard isThreadVisible else { return }
            await viewModel.reconcileVisibleRoom()
        }
        .alertPrompt(item: $viewModel.alertPrompt)
        .sheet(isPresented: $viewModel.isSummarySheetPresented) {
            ThreadSummarySheet(viewModel: viewModel)
        }
        // 대상이 곧 표시 조건이라 `item:` 을 쓴다 — 성공하면 ViewModel 이 대상을 비워 시트가 닫힌다.
        .sheet(item: $viewModel.reportTarget) { _ in
            MessageReportSheet(viewModel: viewModel)
        }
        .sheet(item: $emojiPickerTarget) { message in
            EmojiPickerSheet { emoji in
                emojiPickerTarget = nil
                Task { await viewModel.toggleReaction(message, emoji: emoji) }
            }
        }
        // 선택 화면에 전송 버튼이 없어 닫을 때 초대한다 (`ThreadInviteViewModel` 참고).
        .fullScreenCover(isPresented: $isInviteSheetPresented, onDismiss: invite) {
            SelectedChallengerView(
                challenger: $inviteViewModel.invitees,
                selectableMemberIds: inviteViewModel.invitableMemberIds
            )
            .task { await inviteViewModel.loadInvitableMembers() }
        }
        .alertPrompt(item: $inviteViewModel.alertPrompt)
        // 스펙 6.4: 포그라운드 + 최하단일 때만 워터마크를 올린다. 과거를 읽는 중이거나 앱이
        // 백그라운드인 동안 올리면 안 본 메시지까지 읽음 처리된다.
        .onChange(of: readableMessageId) { _, messageId in
            guard let messageId else { return }
            viewModel.markRead(upTo: messageId)
        }
    }

    /// 헤더 ⋯ 풀다운 메뉴 (#1138, 시안 #36).
    ///
    /// 네 묶음(조회·AI / 내 설정 / 운영 / 탈퇴)을 `Section` 으로 나눈다. 파괴적 항목 둘은
    /// 이슈 본문의 "구분선 아래 맨 밑" 규칙을 따라 운영에서 떼어 마지막 묶음에 함께 둔다 —
    /// 실수로 누르기 가장 어려운 자리가 되고, 빨강 두 개가 한곳에 모여 경계도 또렷해진다.
    private var threadMenu: some View {
        Menu {
            Section {
                Button {
                    pathStore.push(
                        CommunityDestination.threadMembers(threadId: viewModel.threadId),
                        on: .community
                    )
                } label: {
                    // 목록 화면이 역할에 따라 관리 메뉴를 열고 닫는다 (#1135). 여기서는 그 결과를
                    // 이름으로만 미리 알려 준다.
                    Label(
                        viewModel.canInvite ? "참여자 관리" : "참여자 보기",
                        systemImage: "person.2"
                    )
                }

                Button {
                    viewModel.isSummarySheetPresented = true
                } label: {
                    Label("대화 요약", systemImage: "apple.intelligence")
                }
                // 온디바이스 모델을 쓸 수 없는 기기에서는 열어 봐야 할 일이 없다 (#1137).
                .disabled(!viewModel.canSummarize)
            }

            Section {
                // 고정·알림은 서버가 참여 중인 멤버에게만 허용한다. 공유는 누구나 된다 (#1432).
                if viewModel.canWrite {
                    Button {
                        Task {
                            await viewModel.togglePin()
                            notifyToggled()
                        }
                    } label: {
                        Label(
                            viewModel.isPinned ? "고정 해제" : "고정",
                            systemImage: viewModel.isPinned ? "pin.slash" : "pin"
                        )
                    }

                    Button {
                        Task {
                            await viewModel.toggleMute()
                            notifyToggled()
                        }
                    } label: {
                        Label(
                            viewModel.isMuted ? "알림 켜기" : "알림 끄기",
                            systemImage: viewModel.isMuted ? "bell" : "bell.slash"
                        )
                    }
                }

                if let shareLink = viewModel.shareLink {
                    ShareLink(
                        item: shareLink,
                        preview: SharePreview(
                            viewModel.sharePreviewTitle,
                            image: Image.umcChannelLogo
                        )
                    ) {
                        Label("링크 공유", systemImage: "square.and.arrow.up")
                    }
                }
            }

            if viewModel.canManageThread {
                Section {
                    if viewModel.canInvite {
                        Button {
                            isInviteSheetPresented = true
                        } label: {
                            Label("참여자 초대", systemImage: "person.badge.plus")
                        }
                    }

                    if let thread = viewModel.header.value, thread.canEdit {
                        Button {
                            pathStore.push(
                                CommunityDestination.threadEdit(thread: thread),
                                on: .community
                            )
                        } label: {
                            Label("스레드 편집", systemImage: "pencil")
                        }
                    }
                }
            }

            // 비참여자에게는 나갈 방도, 지울 권한도 없다.
            if viewModel.canWrite {
                Section {
                    if viewModel.canEditThread {
                        Button(role: .destructive) {
                            viewModel.confirmDeleteThread()
                        } label: {
                            Label("스레드 삭제", systemImage: "trash")
                        }
                    }

                    Button(role: .destructive) {
                        viewModel.confirmLeave()
                    } label: {
                        Label("나가기", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("스레드 메뉴")
    }

    /// 토글이 끝난 뒤 확정된 값을 리스트에 넘긴다.
    ///
    /// 낙관적 갱신이 실패해 되돌아간 경우까지 같은 통로로 흘려보내야 리스트가 방과 어긋나지 않는다.
    private func notifyToggled() {
        guard let thread = viewModel.header.value else { return }
        onThreadToggled(thread)
    }

    /// 잠깐 떴다 사라지는 안내 문구. 쿨다운과 신고 접수가 같은 모양을 쓴다.
    private func noticeCapsule(_ notice: String) -> some View {
        Text(notice)
            .appFont(.caption1, color: .grey000)
            .padding(.horizontal, DefaultSpacing.spacing12)
            .padding(.vertical, DefaultSpacing.spacing8)
            .background(Color.grey800, in: .capsule)
            .padding(.bottom, DefaultSpacing.spacing8)
            .transition(.opacity)
    }

    /// 비참여자 하단 안내 (#1432). 입력창과 같은 glass 카드 자리에 둔다.
    ///
    /// 서버는 비참여자에게 실시간을 보내지 않는다. 새로고침이 헤더와 최신 페이지를 다시 읽어
    /// 새 메시지를 붙이고, 그사이 초대를 받았으면 입력창으로 바뀐다.
    private var readOnlyBar: some View {
        HStack(spacing: 0) {
            Text(Constants.readOnlyNotice)
                .appFont(.subheadline, color: .grey600)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                Task { await viewModel.backfill() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .foregroundStyle(Color.grey600)
                    .frame(
                        minWidth: Constants.minimumTapTarget,
                        minHeight: Constants.minimumTapTarget
                    )
                    .contentShape(.rect)
            }
            .accessibilityLabel(Constants.readOnlyRefreshLabel)
        }
        .padding(.leading, DefaultSpacing.spacing16)
        .padding(.trailing, DefaultSpacing.spacing4)
        .padding(.vertical, DefaultSpacing.spacing4)
        .glassEffect(.regular, in: .rect(cornerRadius: DefaultConstant.cornerRadius))
        .padding(.horizontal, DefaultSpacing.spacing16)
        .padding(.vertical, DefaultSpacing.spacing8)
    }

    private var threadSubtitle: String {
        guard let thread = viewModel.header.value else { return "" }
        return "\(thread.category.displayName) · \(thread.memberCountText)"
    }

    private func navigationHeader(_ thread: CommunityThread) -> some View {
        VStack(spacing: Constants.headerLineSpacing) {
            Text(thread.title)
                .appFont(.callout, weight: .semibold)
                .foregroundStyle(Color.grey900)

            Text("\(thread.category.displayName) · \(thread.memberCountText)")
                .appFont(.caption1, color: .grey600)
        }
        .accessibilityElement(children: .combine)
    }

    /// 헤더와 히스토리 첫 페이지는 한 몸이라 상태도 하나다 (Task 16). 실패는 인라인 재시도로
    /// 끝낸다 — `load()` 는 최신 페이지로 리셋하므로 올려다보던 과거는 다시 스크롤해야 한다.
    @ViewBuilder
    private var content: some View {
        switch viewModel.header {
        case .idle, .loading:
            MessageListSkeleton()

        case .loaded:
            // 컴포저는 이 분기 밖(헤더 존재 여부)에 걸려 있어 빈 방에서도 그대로 살아 있다.
            if viewModel.messages.isEmpty {
                emptyMessages
            } else {
                messageList
            }

        case .failed(let error):
            RetryContentUnavailableView(
                title: Constants.loadFailureTitle,
                systemImage: "exclamationmark.triangle",
                description: error.userMessage,
                isRetrying: false,
                error: error
            ) {
                await viewModel.load()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 메시지 0건 (스펙 #14). 컴포저는 계속 쓸 수 있으므로 여기서는 유도 문구만 낸다.
    /// 비참여자는 보낼 수 없으니 유도 문구를 뺀다.
    private var emptyMessages: some View {
        ContentUnavailableView(
            Constants.emptyTitle,
            systemImage: "bubble.left.and.bubble.right",
            description: viewModel.canWrite ? Text(Constants.emptyDescription) : nil
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `.defaultScrollAnchor(.bottom)` 이 진입 시 최하단 착지와 새 메시지 추종을 둘 다 처리한다.
    /// `ScrollViewReader` 는 플로팅을 눌렀을 때만 쓴다 — 상시로 스크롤을 밀면 사용자가 위를
    /// 읽는 중에도 끌려 내려가 성가시다.
    private var messageList: some View {
        ScrollViewReader { proxy in
            scrollableMessages
                .overlay(alignment: .bottom) { newMessageOverlay(proxy: proxy) }
                // 인용 블록 탭 → 원본으로 이동 (시안 #38). 대상이 이미 불러온 메시지일 때만
                // ViewModel 이 값을 채우므로 여기서는 존재 여부만 보고 옮기면 된다.
                .onChange(of: viewModel.quoteScrollTarget) { _, messageId in
                    guard let messageId else { return }
                    withAnimation { proxy.scrollTo(messageId, anchor: .center) }
                    viewModel.clearQuoteScrollTarget()
                }
        }
    }

    /// 플로팅을 담는 층. `animation` 을 스크롤 뷰가 아니라 여기에 걸어 둔다 — 위에 걸면 같은
    /// 순간에 함께 바뀌는 메시지 배열까지 애니메이션 대상이 된다.
    private func newMessageOverlay(proxy: ScrollViewProxy) -> some View {
        ZStack {
            if viewModel.newMessageCount > 0 {
                newMessagePill(proxy: proxy)
                    .padding(.bottom, Constants.newMessagePillBottomPadding)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: viewModel.newMessageCount)
    }

    private var scrollableMessages: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                if viewModel.isLoadingOlder {
                    ProgressView()
                        .padding(.vertical, DefaultSpacing.spacing8)
                }

                let indexed = Array(viewModel.messages.enumerated())
                ForEach(indexed, id: \.element.id) { index, message in
                    if let dividerDate = Self.dividerDate(at: index, in: viewModel.messages) {
                        DateDivider(date: dividerDate)
                    }

                    VStack(alignment: .leading, spacing: DefaultSpacing.spacing4) {
                        if viewModel.isMessageHidden(message) {
                            VStack(alignment: .leading, spacing: DefaultSpacing.spacing4) {
                                Text("차단한 회원의 메시지입니다.")
                                    .appFont(.subheadline, color: .grey600)
                                Button("차단 해제") { viewModel.requestBlock(message) }
                                    .frame(minHeight: Constants.minimumTapTarget)
                            }
                            .padding(DefaultSpacing.spacing12)
                        } else {
                            MessageBubble(
                                message: viewModel.displayedMessage(message),
                                isMine: viewModel.isMine(message),
                                showsTime: Self.showsTime(at: index, in: viewModel.messages),
                                onRetry: { Task { await viewModel.retry(message) } },
                                onReact: { emoji in
                                    Task { await viewModel.toggleReaction(message, emoji: emoji) }
                                },
                                onQuoteTap: { viewModel.scrollToQuoted($0) },
                                isActionTargeted: actionTargetID == message.id,
                                onRequestActions: { showActions(for: message) },
                                isReadOnly: !viewModel.canWrite,
                                onOpenProfile: viewModel.blockStore == nil ? nil : {
                                    profileTarget = message
                                }
                            )
                        }
                    }
                    .id(message.id)
                    .accessibilityFocused($focusedMessageID, equals: message.id)
                    .task { await viewModel.loadOlderIfNeeded(currentItem: message) }
                }
            }
            .padding(.horizontal, DefaultSpacing.spacing16)
            .adaptiveReadableWidth()
        }
        .defaultScrollAnchor(.bottom)
        // 오버레이가 떠 있는 동안 스크롤되면 딤에 뚫어 둔 구멍이 말풍선과 어긋난다.
        .scrollDisabled(actionTargetID != nil)
        .scrollDismissesKeyboard(.interactively)
        .onScrollGeometryChange(for: Bool.self) { geometry in
            // `containerSize` 는 위아래 인셋(네비게이션 바·떠 있는 컴포저)을 뺀 높이라 오프셋에
            // 더하면 네비게이션 바 높이만큼 모자라 최하단에서도 false 가 된다. `visibleRect` 는
            // 프레임 전체라 컴포저가 덮는 하단 인셋만 빼면 카드 위로 실제 보이는 끝이 나온다.
            geometry.visibleRect.maxY - geometry.contentInsets.bottom
                >= geometry.contentSize.height - Constants.bottomProximity
        } action: { _, isNearBottom in
            self.isNearBottom = isNearBottom
            // 플로팅 카운트는 ViewModel 이 세고, "지금 최하단인가" 는 화면만 안다.
            viewModel.updateNearBottom(isNearBottom)
        }
    }

    /// 위를 읽는 동안 도착한 메시지 안내 (스펙 #35).
    private func newMessagePill(proxy: ScrollViewProxy) -> some View {
        Button {
            scrollToBottom(proxy: proxy)
        } label: {
            HStack(spacing: DefaultSpacing.spacing4) {
                Image(systemName: "arrow.down")
                    .font(.system(size: Constants.newMessagePillIconSize, weight: .semibold))

                Text("새 메시지 \(viewModel.newMessageCount)개")
            }
            .appFont(.caption1, weight: .semibold, color: .grey000)
            .padding(.horizontal, DefaultSpacing.spacing16)
            // 캡슐 자체는 문구 크기로 두고 탭 영역만 44pt 로 넓힌다.
            .frame(minHeight: Constants.minimumTapTarget)
            .background(Color.teal500, in: .capsule)
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("새 메시지 \(viewModel.newMessageCount)개, 최신 메시지로 이동")
    }

    // MARK: - Computed Property

    private var isThreadVisible: Bool {
        Self.isThreadVisible(
            isAppeared: isRoomAppeared,
            scenePhase: scenePhase,
            selectedTab: pathStore.selectedTab,
            roomDepth: roomDepth,
            currentDepth: pathStore.depth(of: .community),
            isRoomAvailable: viewModel.header.value != nil && viewModel.ejectionNotice == nil
                && !viewModel.didLeave && !viewModel.shouldDismiss,
            isObscured: isInviteSheetPresented || viewModel.isSummarySheetPresented
                || viewModel.reportTarget != nil || emojiPickerTarget != nil || profileTarget != nil
                || viewModel.alertPrompt != nil || inviteViewModel.alertPrompt != nil
        )
    }

    private func updateForegroundThread() {
        if isThreadVisible {
            foregroundThreadStore?.show(threadId: viewModel.threadId, owner: visibilityOwner)
        } else {
            foregroundThreadStore?.hide(owner: visibilityOwner)
        }
    }

    private var readableMessageId: String? {
        Self.readableMessageId(
            scenePhase: scenePhase,
            isNearBottom: isNearBottom,
            messages: viewModel.messages
        )
    }

    private var actionTargetMessage: ThreadMessage? {
        guard let actionTargetID else { return nil }
        return viewModel.messages.first { $0.id == actionTargetID }
    }

    // MARK: - Function

    private func invite() {
        Task {
            guard let count = await inviteViewModel.invite() else { return }
            viewModel.applyInvited(count: count)
        }
    }

    /// 오버레이의 반응 바·답장·신고·삭제는 모두 쓰기라 비참여자에게는 띄우지 않는다 (#1432).
    private func showActions(for message: ThreadMessage) {
        guard viewModel.canWrite || viewModel.canBlock(message) else { return }
        // 오버레이는 키보드를 뺀 높이를 모른다. 키보드가 떠 있으면 말풍선 아래로 놓인 메뉴가
        // 그 밑에 깔린다 (#1684). 초안은 ViewModel 의 `draft` 에 남으므로 포커스만 내린다.
        isComposerFocused = false
        withAnimation(reduceMotion ? nil : .snappy) { actionTargetID = message.id }
    }

    private func dismissActions() {
        let messageId = actionTargetID
        withAnimation(reduceMotion ? nil : .snappy) { actionTargetID = nil }
        focusedMessageID = messageId
    }

    private func perform(_ action: MessageAction, on message: ThreadMessage) {
        dismissActions()

        switch action {
        case .reply:
            viewModel.requestReply(message)
            // 메뉴를 열 때 내린 키보드를 되돌린다. 답장·수정은 고르자마자 입력이 이어진다.
            isComposerFocused = true
        case .copy:
            viewModel.copyContent(message)
        case .edit:
            viewModel.requestEdit(message)
            isComposerFocused = true
        case .report:
            viewModel.requestReport(message)
        case .delete:
            viewModel.requestDelete(message)
        case .block, .unblock:
            viewModel.requestBlock(message)
        }
    }

    /// 최하단으로 내려간다. 마지막 항목이 `LazyVStack` 에서 아직 만들어지지 않았어도
    /// `scrollTo` 가 위치를 잡아 준다.
    private func scrollToBottom(proxy: ScrollViewProxy) {
        guard let lastMessageId = viewModel.messages.last?.id else { return }

        // 누른 순간 이미 최하단으로 가기로 정해졌다. 스크롤이 끝나고 geometry 콜백이 올 때까지
        // 기다리면 그동안 배지가 남아 눌리지 않은 것처럼 보인다.
        viewModel.updateNearBottom(true)
        withAnimation { proxy.scrollTo(lastMessageId, anchor: .bottom) }
    }

    /// 스택에 보존된 방과 실제 표시 중인 방을 구분한다.
    static func isThreadVisible(
        isAppeared: Bool,
        scenePhase: ScenePhase,
        selectedTab: NavigationTab,
        roomDepth: Int?,
        currentDepth: Int,
        isRoomAvailable: Bool,
        isObscured: Bool
    ) -> Bool {
        isAppeared && scenePhase == .active && selectedTab == .community
            && roomDepth == currentDepth && isRoomAvailable && !isObscured
    }

    /// 읽음 워터마크로 올릴 메시지. 게이팅 조건 세 가지(포그라운드·최하단·표시할 메시지 존재)를
    /// 한 값으로 합쳐 두면 어느 것이 바뀌든 `onChange` 한 곳만 반응하면 된다.
    ///
    /// 미확정 버블의 가짜 id 는 ViewModel 이 걸러 내므로 여기서 다시 보지 않는다.
    static func readableMessageId(
        scenePhase: ScenePhase,
        isNearBottom: Bool,
        messages: [ThreadMessage]
    ) -> String? {
        guard scenePhase == .active, isNearBottom else { return nil }
        return messages.last?.id
    }

    /// 앞 메시지와 날짜가 다를 때만 구분선을 넣는다. 첫 메시지 앞에는 항상 넣는다.
    static func dividerDate(at index: Int, in messages: [ThreadMessage]) -> Date? {
        guard messages.indices.contains(index) else { return nil }
        let current = messages[index].createdAt

        guard index > messages.startIndex else { return current }
        let previous = messages[index - 1].createdAt
        return Calendar.current.isDate(previous, inSameDayAs: current) ? nil : current
    }

    /// 시간 라벨을 붙일지. 같은 발신자가 같은 분에 이어 보낸 묶음에서는 마지막 말풍선에만 붙인다.
    ///
    /// 날짜 구분선은 따로 보지 않는다 — 날짜가 바뀌면 분도 반드시 달라 묶음이 이미 끊긴다.
    /// 전송 중·실패 메시지에는 시간을 달지 않는다 — 그 자리는 전송 상태 표시가 차지하고, 시각도
    /// 서버 값이 아니다. 묶음에도 끼우지 않아서 뒤에 실패가 남아도 앞 메시지의 시간은 남는다.
    static func showsTime(at index: Int, in messages: [ThreadMessage]) -> Bool {
        guard messages.indices.contains(index) else { return false }
        let current = messages[index]
        guard current.type != .system, current.deliveryState == .sent else { return false }

        let nextIndex = index + 1
        guard messages.indices.contains(nextIndex) else { return true }
        let next = messages[nextIndex]

        let continuesGroup = next.type != .system
            && next.senderId == current.senderId
            && next.deliveryState == .sent
            && Calendar.current.isDate(
                current.createdAt,
                equalTo: next.createdAt,
                toGranularity: .minute
            )
        return !continuesGroup
    }
}
