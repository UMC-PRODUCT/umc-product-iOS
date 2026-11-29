//
//  TabSplitView.swift
//  CoreRouting
//
//  Created by euijjang97 on 11/29/26.
//

import SwiftUI

/// 분할 탭의 목록과 상세 스택을 창 크기와 무관하게 유지한다.
public struct TabSplitView<Sidebar: View, Detail: View>: View {
    @Environment(PathStore.self) private var pathStore
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var visibility: NavigationSplitViewVisibility = .all

    private let tab: NavigationTab
    private let sidebar: () -> Sidebar
    private let detail: (AnyHashable?) -> Detail

    public init(
        _ tab: NavigationTab,
        @ViewBuilder sidebar: @escaping () -> Sidebar,
        @ViewBuilder detail: @escaping (AnyHashable?) -> Detail
    ) {
        self.tab = tab
        self.sidebar = sidebar
        self.detail = detail
    }

    public var body: some View {
        NavigationSplitView(columnVisibility: $visibility) {
            sidebar()
                .navigationSplitViewColumnWidth(min: 280, ideal: 320, max: 380)
                .navigationDestination(item: selection) { root in
                    selectedDetail(root)
                }
        } detail: {
            detail(nil)
        }
        .navigationSplitViewStyle(.balanced)
        .onChange(of: sizeClass) { _, sizeClass in
            if sizeClass == .regular { visibility = .all }
        }
    }

    private var selection: Binding<AnyHashable?> {
        Binding(
            get: { pathStore.detailRoot(of: tab) },
            set: { root in
                if root == nil { pathStore.popToRoot(tab) }
            }
        )
    }

    private func selectedDetail(_ root: AnyHashable) -> some View {
        NavigationStack(path: Binding(
            get: { pathStore[tab] },
            set: { pathStore[tab] = $0 }
        )) {
            detail(root)
                .environment(\.closeDetailRoot, CloseDetailRootAction { close(root) })
                .toolbar {
                    if sizeClass == .regular, pathStore[tab].isEmpty {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                close(root)
                            } label: {
                                Label("상세 닫기", systemImage: "xmark")
                            }
                        }
                    }
                }
        }
    }

    private func close(_ root: AnyHashable) {
        guard root == pathStore.detailRoot(of: tab) else { return }
        pathStore.popToRoot(tab)
    }
}

/// 상세 열 루트는 선택을 해제하고, 하위 화면과 모달은 기본 닫기 동작을 사용한다.
public struct CloseDetailRootAction {
    private let close: (@MainActor () -> Void)?

    public init() {
        close = nil
    }

    fileprivate init(close: @escaping @MainActor () -> Void) {
        self.close = close
    }

    @MainActor
    public func callAsFunction(or dismiss: DismissAction) {
        if let close {
            close()
        } else {
            dismiss()
        }
    }
}

public extension EnvironmentValues {
    @Entry var closeDetailRoot = CloseDetailRootAction()
}
