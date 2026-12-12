import SwiftUI

/// Signed out → Welcome. Signed in without a family → Create or join. Otherwise the app.
struct RootView: View {
    @EnvironmentObject private var session: AppSession

    var body: some View {
        Group {
            switch session.phase {
            case .loading:
                OpeningFamilyView().transition(.opacity)
            case .signedOut:
                WelcomeView().phoneWidth().transition(.opacity)
            case .needsFamily:
                CreateOrJoinView().phoneWidth().transition(.opacity)
            case .ready:
                if let store = session.store {
                    MainTabsView()
                        .overlay { ProblemBanner() }
                        .environmentObject(store)
                        // A different family or person gets a fresh app (tabs, stacks).
                        .id(ObjectIdentifier(store))
                        .transition(.opacity.combined(with: .scale(scale: 0.98)))
                }
            }
        }
        .animation(.easeInOut(duration: 0.3), value: session.phase)
    }
}

/// While the family downloads after sign-in.
private struct OpeningFamilyView: View {
    var body: some View {
        VStack(spacing: 14) {
            ProgressView().controlSize(.large)
            Text("Opening your family…")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Theme.ink2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background.ignoresSafeArea())
    }
}

/// A change the server refused, shown for a few seconds at the top.
private struct ProblemBanner: View {
    @EnvironmentObject private var store: FamilyStore

    var body: some View {
        VStack {
            if let problem = store.problem {
                Text(problem)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .background(Theme.ink.opacity(0.92), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding(.horizontal, 20)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .onTapGesture { store.problem = nil }
                    .task(id: problem) {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        withAnimation(Theme.spring) { store.problem = nil }
                    }
            }
            Spacer()
        }
        .animation(Theme.spring, value: store.problem)
    }
}

private extension View {
    /// Sign-in and family set-up keep the phone's width on a tablet, centred.
    func phoneWidth() -> some View {
        frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(Theme.background.ignoresSafeArea())
    }
}

struct MainTabsView: View {
    @EnvironmentObject private var session: AppSession
    @EnvironmentObject private var store: FamilyStore
    @StateObject private var router = Router()
    @StateObject private var gate = PremiumGate()

    var body: some View {
        // Tablet design: the layout follows the window width (iPad Split View falls back to the phone).
        GeometryReader { proxy in
            let layout = LayoutClass(width: proxy.size.width)
            chrome(layout)
                .environment(\.layoutClass, layout)
                .overlay {
                    if let request = router.newTask {
                        NewTaskSheetOverlay(request: request, available: proxy.size)
                    }
                }
                .animation(Theme.spring, value: router.newTask)
                .background(keyboardShortcuts)
                .onAppear { router.layout = layout }
                .onChange(of: layout) { router.layout = $0 }
        }
        .environmentObject(router)
        .environmentObject(gate)
        // 9 · Payment (parents) and 9b · Locked feature (everyone else).
        .fullScreenCover(isPresented: $gate.showPaywall) {
            PaywallView(feature: gate.paywallFeature)
                .environmentObject(store)
                .environmentObject(router)
        }
        .sheet(item: $gate.lockedFeature) { feature in
            LockedFeatureSheet(feature: feature).environmentObject(store)
        }
        .task { await syncPremium() }
        // A tapped reminder, or "View task" on an urgent alarm: open that task.
        .onReceive(NotificationManager.shared.$openTaskID) { id in
            guard let id else { return }
            NotificationManager.shared.openTaskID = nil
            guard store.task(id) != nil else { return }
            router.tab = .home
            router.push(.taskDetail(id))
        }
        .onAppear {
            #if DEBUG
            // Simulator checks: `simctl launch … -startTab Calendar` opens that tab.
            let args = ProcessInfo.processInfo.arguments
            if let i = args.firstIndex(of: "-startTab"), i + 1 < args.count,
               let tab = AppTab.allCases.first(where: { $0.title == args[i + 1] }) {
                router.tab = tab
            }
            // `-openPermissions` opens Reminders & alarms.
            if args.contains("-openPermissions") { router.push(.reminderPermissions) }
            // `-openLinkPhone` opens Use on another phone.
            if args.contains("-openLinkPhone") {
                router.tab = .family
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { router.push(.linkPhone) }
            }
            // `-useAs Sara` uses the demo family as that member (same as Debug → Use the app as).
            if let i = args.firstIndex(of: "-useAs"), i + 1 < args.count, store.isDemo,
               let member = store.family.members.first(where: { $0.name == args[i + 1] }) {
                store.switchUser(to: member.id)
            }
            // `-openMyProfile` opens my own member profile (Sign out / Delete my account).
            if args.contains("-openMyProfile") {
                router.tab = .family
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { router.push(.memberProfile(store.me.id)) }
            }
            // `-openTask "Pick up Ali from school"` opens that task.
            if let i = args.firstIndex(of: "-openTask"), i + 1 < args.count,
               let task = store.tasks.first(where: { $0.title == args[i + 1] }) {
                router.tab = .home
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { router.push(.taskDetail(task.id)) }
            }
            #endif
            // Right after creating a family, go straight to adding the first member.
            guard session.shouldPromptAddMember else { return }
            session.shouldPromptAddMember = false
            router.tab = .family
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { router.push(.addMember) }
        }
    }

    /// Picks up renewals (or a purchase made on another device with this Apple ID) on launch.
    private func syncPremium() async {
        let premium = PremiumStore.shared
        await premium.load()
        // Only real App Store purchases: an Xcode test purchase can't be checked by the server,
        // so it must not make this phone look Premium when the rest of the family isn't.
        guard store.permissions.canPay, let subscription = premium.subscription, subscription.transactionID != nil,
              subscription.expiresAt > (store.family.premium?.expiresAt ?? .distantPast) else { return }
        store.activatePremium(productID: subscription.productID,
                              expiresAt: subscription.expiresAt,
                              isTrial: subscription.isTrial,
                              transactionID: subscription.transactionID)
    }

    // MARK: - Chrome per layout

    @ViewBuilder
    private func chrome(_ layout: LayoutClass) -> some View {
        switch layout {
        case .compact:
            // The bar floats over the screens; each root screen reserves its height itself
            // (a safe-area inset on the stacks is ignored, as their navigation bar is hidden).
            tabStacks(bottomInset: FamilyTabBar.height)
                .overlay(alignment: .bottom) {
                    // Hidden on pushed pages such as New Task, which have their own bottom button.
                    if router.isAtRoot {
                        FamilyTabBar()
                            .ignoresSafeArea(.keyboard, edges: .bottom)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(.quick(0.3), value: router.isAtRoot)
        case .medium:
            // A real row above the screens (a safe-area inset is ignored by stacks with a hidden bar).
            VStack(spacing: 0) {
                if router.isAtRoot {
                    TabletTopTabBar()
                        .frame(maxWidth: .infinity)
                        .background(Theme.background)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                tabStacks()
            }
                .overlay(alignment: .bottomTrailing) {
                    if router.isAtRoot {
                        NewTaskFloatingButton().transition(.scale.combined(with: .opacity))
                    }
                }
                .animation(.quick(0.3), value: router.isAtRoot)
        case .expanded:
            HStack(spacing: 0) {
                TabletSidebar()
                Rectangle().fill(Theme.line).frame(width: 1).ignoresSafeArea()
                tabStacks()
            }
        }
    }

    private func tabStacks(bottomInset: CGFloat = 0) -> some View {
        ZStack {
            // All tabs stay alive so each keeps its scroll position and navigation stack.
            ForEach(AppTab.allCases, id: \.self) { tab in
                let isSelected = router.tab == tab
                NavigationStack(path: router.path(for: tab)) {
                    rootView(for: tab)
                        .safeAreaInset(edge: .bottom, spacing: 0) {
                            Color.clear.frame(height: bottomInset)
                        }
                        .navigationDestination(for: Route.self) { RouteView(route: $0) }
                }
                .opacity(isSelected ? 1 : 0)
                .allowsHitTesting(isSelected)
                .accessibilityHidden(!isSelected)
            }
        }
    }

    /// Hardware keyboard: ⌘N new task, ⌘F search, ⌘1–4 tabs.
    private var keyboardShortcuts: some View {
        ZStack {
            Button("New task") { router.push(.newTask(templateID: nil)) }
                .keyboardShortcut("n", modifiers: .command)
            Button("Search") { router.push(.search) }
                .keyboardShortcut("f", modifiers: .command)
            ForEach(Array(AppTab.allCases.enumerated()), id: \.element) { index, tab in
                Button(tab.title) { router.tab = tab }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        .opacity(0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func rootView(for tab: AppTab) -> some View {
        switch tab {
        case .home: TaskListDetail(tab: .home) { HomeView() }
        case .calendar: CalendarScreen()
        case .family: FamilyListDetail()
        case .inbox: TaskListDetail(tab: .inbox) { InboxView() }
        }
    }
}

struct RouteView: View {
    let route: Route

    var body: some View {
        switch route {
        case .newTask(let templateID): NewTaskView(templateID: templateID)
        case .editTask(let id): NewTaskView(templateID: nil, editingTaskID: id)
        case .taskDetail(let id): TaskDetailView(taskID: id)
        case .shortcuts: ShortcutsView()
        case .editTemplate(let id): TemplateEditorView(templateID: id)
        case .editPlace(let id): PlaceEditorView(placeID: id)
        case .editTime(let id): TimeEditorView(timeID: id)
        case .reviewPlaceRequest(let id): PlaceEditorView(placeID: nil, requestID: id)
        case .addMember: AddMemberView()
        case .invite(let id): InviteView(memberID: id)
        case .memberProfile(let id): MemberProfileView(memberID: id)
        case .search: SearchView()
        case .sounds: SoundsView()
        case .linkPhone: LinkPhoneView()
        case .reminderPermissions: ReminderPermissionsView()
        case .tonePicker(let kind): TonePickerView(kind: kind)
        }
    }
}

// MARK: - Tab bar with the centre ＋ button

struct FamilyTabBar: View {
    /// Height above the home indicator; root screens leave this much room at the bottom.
    static let height: CGFloat = 58

    @EnvironmentObject private var router: Router
    @EnvironmentObject private var store: FamilyStore

    var body: some View {
        HStack(spacing: 0) {
            item(.home)
            item(.calendar)
            Button {
                router.push(.newTask(templateID: nil))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 54, height: 54)
                    .background(Theme.ink, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.28), radius: 10, y: 6)
            }
            .buttonStyle(PressableStyle())
            .offset(y: -16)
            .frame(maxWidth: .infinity)
            .accessibilityLabel("New task")
            .haptic(.light, trigger: router.isAtRoot) { _, atRoot in !atRoot }
            item(.family)
            item(.inbox, badge: !store.incomingRequests.isEmpty || !store.premiumRequests.isEmpty
                   || !store.pendingPlaceRequests.isEmpty
                   || store.myPlaceRequests.contains { $0.status != .pending })
        }
        .padding(.top, 8)
        .frame(height: Self.height, alignment: .top)
        // The divider sits in the background so the raised ＋ button covers it.
        .background(alignment: .top) {
            ZStack(alignment: .top) {
                Theme.surface.ignoresSafeArea(edges: .bottom)
                Rectangle().fill(Theme.line).frame(height: 1)
            }
        }
    }

    private func item(_ tab: AppTab, badge: Bool = false) -> some View {
        let isSelected = router.tab == tab
        return Button {
            router.tab = tab
        } label: {
            VStack(spacing: 4) {
                Image(systemName: isSelected ? tab.selectedIcon : tab.icon)
                    .font(.system(size: 20))
                    .bounceEffect(value: isSelected)
                    .overlay(alignment: .topTrailing) {
                        if badge {
                            Circle().fill(Theme.urgent).frame(width: 8, height: 8).offset(x: 4, y: -2)
                        }
                    }
                Text(tab.title).font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(isSelected ? Theme.brand : Theme.ink3)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .haptic(.selection, trigger: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#Preview {
    MainTabsView().previewEnvironment()
}
