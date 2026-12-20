//
//  MenuBarPanelManager.swift
//  leanring-buddy
//
//  Manages the custom borderless NSPanel that drops down from the Pace
//  notch/menu-bar overlay. The panel hosts a SwiftUI view
//  (CompanionPanelView) via NSHostingView.
//
//  The panel is non-activating so it does not steal focus from the user's
//  current app, and auto-dismisses when the user clicks outside.
//

import AppKit
import Combine
import QuartzCore
import SwiftUI

enum PaceExplanationAutoClose {
    static let delay: Duration = .seconds(30)
    static let windowIdentifier = NSUserInterfaceItemIdentifier("PaceExplanation")
}

extension Notification.Name {
    static let paceDismissPanel = Notification.Name("paceDismissPanel")
    static let paceNotchConversationVisibilityChanged = Notification.Name("paceNotchConversationVisibilityChanged")
    /// Posted by `CompanionManager` when the notch chat shortcut fires,
    /// so the panel manager can bring the panel forward without the
    /// manager needing a direct reference to it. Mirrors the existing
    /// `paceDismissPanel` pattern.
    static let paceShowPanel = Notification.Name("paceShowPanel")
}

/// Custom NSPanel subclass that can become the key window even with
/// .nonactivatingPanel style, allowing text fields to receive focus.
final class PaceConversationPanelWindow: NSPanel {
    var preservesPhysicalNotchAnchor = false

    override var canBecomeKey: Bool { true }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        // AppKit's menu-bar avoidance would detach the conversation from its hardware anchor.
        if preservesPhysicalNotchAnchor { return frameRect }
        return super.constrainFrameRect(frameRect, to: screen)
    }
}

@MainActor
private final class PaceConversationPanelSurfaceModel: ObservableObject {
    @Published var placement: PaceConversationPanelPlacement = .anchored(.zero)
    @Published var presentation: PaceConversationPanelPresentation = .hidden
}

private struct PaceConversationPanelSurface: View {
    @ObservedObject var companionManager: CompanionManager
    @ObservedObject var chatSession: PaceChatSession
    @ObservedObject var surfaceModel: PaceConversationPanelSurfaceModel
    @ObservedObject var companionControlCenter: PaceCompanionControlCenter
    let usesChatPanelAsPrimarySurface: Bool

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if let notchGeometry {
                    PaceSeamNotchHeader(
                        physicalHousingWidth: notchGeometry.physicalHousingFrame.width,
                        physicalHousingHeight: notchGeometry.physicalHousingFrame.height,
                        signalState: companionManager.nativeEffectiveSignalState,
                        isOffDeviceTurn: companionManager.isOffDeviceTurnInFlight,
                        isExpanded: true,
                        isCameraActive: companionControlCenter.activeSources.contains(.camera),
                        isScreenActive: companionManager.isWatchModeEnabled
                            || companionControlCenter.activeSources.contains(.screen),
                        hasUnreadScreenSuggestion: chatSession.hasUnreadScreenSuggestion,
                        persistentStatus: companionControlCenter.runtimeStatusText,
                        companionStatusColor: companionStatusColor,
                        onBrandTap: {
                            companionManager.handleMicrophoneButtonTapped()
                        },
                        onChatTap: {
                            NotificationCenter.default.post(
                                name: .paceDismissPanel, object: PaceExplanationDismissalIntent.userInitiated)
                        }
                    )
                    .accessibilityValue(headerAccessibilityValue)
                }
                // Placement changes only the chrome around this persistent chat subtree.
                if usesChatPanelAsPrimarySurface {
                    PaceChatPanelView(
                        companionManager: companionManager,
                        contentSize: notchGeometry == nil ? surfaceModel.placement.frame.size : nil,
                        composerFocusRequestID: surfaceModel.presentation.composerFocusRequestID)
                } else {
                    PacePanelChatView(
                        companionManager: companionManager,
                        isEmbeddedInNotch: notchGeometry != nil,
                        contentSize: surfaceModel.placement.frame.size,
                        composerFocusRequestID: surfaceModel.presentation.composerFocusRequestID)
                }
            }
            // Reveal the settled layout as the window expands. Relaying out the
            // transcript at every intermediate size makes the composer and text jump.
            .frame(width: panelContentSize.width, height: panelContentSize.height, alignment: .top)
            .background(notchGeometry == nil ? Color.clear : .black)
            .clipShape(PaceConversationPanelChromeClip(isEmbeddedInNotch: notchGeometry != nil))
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            .clipped()
        }
        .onExitCommand {
            NotificationCenter.default.post(
                name: .paceDismissPanel, object: PaceExplanationDismissalIntent.userInitiated)
        }
    }

    private var panelContentSize: CGSize { surfaceModel.placement.frame.size }

    private var notchGeometry: PaceLivingNotchGeometry? {
        guard case .physicalNotch(let geometry) = surfaceModel.placement else { return nil }
        return geometry
    }

    private var companionStatusColor: Color? {
        guard companionControlCenter.preferences.isCompanionModeEnabled,
            companionControlCenter.activeSources.isEmpty
        else { return nil }
        switch companionControlCenter.runtimeState {
        case .observing: return .green
        case .interpreting: return .cyan
        case .paused: return .yellow
        case .degraded: return .orange
        case .privacyBlocked: return .red
        case .off, .starting: return .gray
        }
    }

    private var headerAccessibilityValue: String {
        var descriptions: [String] = []
        if companionControlCenter.activeSources.contains(.camera) { descriptions.append("Camera active") }
        if companionManager.isWatchModeEnabled || companionControlCenter.activeSources.contains(.screen) {
            descriptions.append("Screen active")
        }
        if companionControlCenter.preferences.isCompanionModeEnabled {
            descriptions.append("Companion mode \(companionControlCenter.runtimeStatusText)")
        }
        if companionManager.isOffDeviceTurnInFlight { descriptions.append("Off-device request active") }
        if chatSession.hasUnreadScreenSuggestion { descriptions.append("Unread screen suggestion") }
        return descriptions.joined(separator: ". ")
    }
}

private struct PaceConversationPanelChromeClip: Shape {
    let isEmbeddedInNotch: Bool

    func path(in rect: CGRect) -> Path {
        if isEmbeddedInNotch {
            return UnevenRoundedRectangle(
                bottomLeadingRadius: DS.Radius.window, bottomTrailingRadius: DS.Radius.window, style: .continuous
            ).path(in: rect)
        }
        // Anchored chat owns its rounding and shadow, so leave its surrounding drawing unmasked.
        return Rectangle().path(in: rect.insetBy(dx: -rect.width, dy: -rect.height))
    }
}

@MainActor
final class MenuBarPanelManager: NSObject {
    private var panel: PaceConversationPanelWindow?
    private let surfaceModel = PaceConversationPanelSurfaceModel()
    var presentation: PaceConversationPanelPresentation { surfaceModel.presentation }
    private var isPanelPresented: Bool { presentation.isPresented }
    private var screenParametersObserver: NSObjectProtocol?
    private var workspaceWakeObserver: NSObjectProtocol?
    private let workspaceNotificationCenter: NotificationCenter
    private let activeDisplayCoordinator: PaceActiveDisplayCoordinator
    private var displayRouteObservation: AnyCancellable?
    private var chatAppearanceObservation: AnyCancellable?
    private var menuBarOccupancyObserver: NSObjectProtocol?
    private var panelAnchorFrameOverride: NSRect?
    private var clickOutsideMonitor: Any?
    private var localClickOutsideMonitor: Any?
    /// When the panel was last shown. Outside-click dismissal is ignored for
    /// a brief grace window after this so the very click/gesture that opened
    /// the panel (e.g. tapping the mascot, which is outside the panel frame)
    /// can't immediately close it.
    private var panelShownAt: Date?
    private var visibilityAnimationGeneration = 0
    private var pendingOutsideDismissalID: UUID?
    private var dismissPanelObserver: NSObjectProtocol?
    private var showPanelObserver: NSObjectProtocol?
    private var conversationPanelPresentationObservation: AnyCancellable?
    private var explanationVoiceStateObservation: AnyCancellable?
    private var explanationInteractionMonitor: Any?
    private var explanationAutoCloseTask: Task<Void, Never>?
    private var explanationAutoCloseGeneration = 0
    private var explanationAutoCloseIsArmed = false
    private let shouldReducePanelMotion: @MainActor () -> Bool
    private let waitForExplanationAutoClose: @MainActor (Duration) async throws -> Void
    private let scheduleOutsideClickDismissal: @MainActor (@escaping @MainActor () -> Void) -> Void
    private let panelPlacementResolver: (@MainActor (PaceActiveDisplayRoute) -> PaceConversationPanelPlacement?)?

    private let companionManager: CompanionManager
    private let usesChatPanelAsPrimarySurface: Bool
    private var panelWidth: CGFloat {
        PaceChatAppearanceStore.shared.appearance.anchoredWidth(
            existing: usesChatPanelAsPrimarySurface ? 320 : PaceQuickPanelMetrics.width)
    }
    private let panelHeight: CGFloat
    init(
        companionManager: CompanionManager,
        activeDisplayCoordinator: PaceActiveDisplayCoordinator = .shared,
        workspaceNotificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        usesChatPanelAsPrimarySurface: Bool? = nil,
        panelPlacementResolver: (@MainActor (PaceActiveDisplayRoute) -> PaceConversationPanelPlacement?)? = nil,
        scheduleOutsideClickDismissal: @escaping @MainActor (@escaping @MainActor () -> Void) -> Void = { dismissal in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: dismissal)
        },
        shouldReducePanelMotion: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        waitForExplanationAutoClose: @escaping @MainActor (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        let shouldUseChatPanelAsPrimarySurface =
            usesChatPanelAsPrimarySurface
            ?? PaceUserPreferencesStore.bool(
                for: .useChatPanelAsPrimarySurface
        )
        self.companionManager = companionManager
        self.activeDisplayCoordinator = activeDisplayCoordinator
        self.workspaceNotificationCenter = workspaceNotificationCenter
        self.shouldReducePanelMotion = shouldReducePanelMotion
        self.waitForExplanationAutoClose = waitForExplanationAutoClose
        self.scheduleOutsideClickDismissal = scheduleOutsideClickDismissal
        self.panelPlacementResolver = panelPlacementResolver
        self.usesChatPanelAsPrimarySurface = shouldUseChatPanelAsPrimarySurface
        if shouldUseChatPanelAsPrimarySurface {
            self.panelHeight = 460
        } else {
            self.panelHeight = PaceQuickPanelMetrics.height
        }
        super.init()
        chatAppearanceObservation = PaceChatAppearanceStore.shared.$appearance
            .map(\.panelWidth)
            .removeDuplicates()
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.repositionVisiblePanel()
            }
        displayRouteObservation = activeDisplayCoordinator.routeChanges.sink { [weak self] _ in
            self?.repositionVisiblePanel(reassertPresentation: true)
        }
        conversationPanelPresentationObservation = companionManager.conversationPanelPresentationRequests.sink {
            [weak self] intent in
            self?.showPanel(intent: intent)
        }
        explanationVoiceStateObservation = companionManager.$voiceState
            .removeDuplicates { $0 == $1 }
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] voiceState in
                self?.handleExplanationVoiceStateChange(voiceState)
            }
        menuBarOccupancyObserver = NotificationCenter.default.addObserver(
            forName: .paceMenuBarOccupancyChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.repositionVisiblePanel() }
        }

        dismissPanelObserver = NotificationCenter.default.addObserver(
            forName: .paceDismissPanel,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let intent = notification.object as? PaceExplanationDismissalIntent ?? .automatic
            MainActor.assumeIsolated { self?.hidePanel(intent: intent) }
        }

        showPanelObserver = NotificationCenter.default.addObserver(
            forName: .paceShowPanel,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let manager = self else { return }
            let presentationIntent = notification.object as? PaceConversationPanelPresentationIntent ?? .interactive
            Task { @MainActor in
                manager.showPanel(intent: presentationIntent)
            }
        }
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.repositionVisiblePanel() }
        }
        workspaceWakeObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.companionManager.prewarmFastAnswerCredentialsIfNeeded()
                self?.repositionVisiblePanel()
            }
        }

    }

    deinit {
        explanationAutoCloseTask?.cancel()
        if let explanationInteractionMonitor { NSEvent.removeMonitor(explanationInteractionMonitor) }
        if let menuBarOccupancyObserver { NotificationCenter.default.removeObserver(menuBarOccupancyObserver) }
        if let screenParametersObserver { NotificationCenter.default.removeObserver(screenParametersObserver) }
        if let workspaceWakeObserver { workspaceNotificationCenter.removeObserver(workspaceWakeObserver) }
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let monitor = localClickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
        }
        if let observer = dismissPanelObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = showPanelObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func togglePanel() {
        if case .interactive = surfaceModel.presentation {
            hidePanel(intent: .userInitiated)
        } else {
            showPanel()
        }
    }

    func togglePanel(anchoredTo anchorFrame: NSRect) {
        panelAnchorFrameOverride = anchorFrame
        activeDisplayCoordinator.selectDisplay(containing: anchorFrame)
        togglePanel()
    }

    /// Non-toggling show anchored to a frame — used when a conversation
    /// starts so the panel reliably appears at the mascot (never closes an
    /// already-open panel mid-turn).
    func showPanel(anchoredTo anchorFrame: NSRect) {
        panelAnchorFrameOverride = anchorFrame
        activeDisplayCoordinator.selectDisplay(containing: anchorFrame)
        showPanel()
    }

    func showPanelForSmokeTest() {
        showPanel()
    }

    /// Entry point for the pace://panel deeplink (Raycast/Shortcuts).
    func showPanelFromDeepLink() {
        showPanel()
    }

    func hidePanelForSmokeTest() {
        hidePanel()
    }

    // MARK: - Panel Lifecycle

    private func showPanel(intent: PaceConversationPanelPresentationIntent = .interactive) {
        if intent.requestsKeyboardFocus {
            if companionManager.activePlannerTier == .museGlimmer { PaceGlimmerRuntime.shared.preload() }
            companionManager.prewarmFastAnswerCredentialsIfNeeded()
        }
        pendingOutsideDismissalID = nil
        PaceMenuBarOccupancyMonitor.shared.start()
        PaceMenuBarOccupancyMonitor.shared.refresh()
        if panel == nil {
            createPanel()
        }

        guard let panel else { return }
        let wasVisible = isPanelPresented
        surfaceModel.presentation = surfaceModel.presentation.presenting(intent)
        positionPanelBelowAnchor(updatesUnchangedFrame: !wasVisible)
        let expandedPanelFrame = surfaceModel.placement.frame.isEmpty ? panel.frame : surfaceModel.placement.frame
        visibilityAnimationGeneration += 1

        if wasVisible == false,
            shouldReducePanelMotion() == false
        {
            let collapsedPanelFrame = surfaceModel.placement.collapsedFrame
            panel.alphaValue = 1
            panel.setFrame(collapsedPanelFrame, display: false)
            if intent.requestsKeyboardFocus {
                panel.makeKeyAndOrderFront(nil)
            }
            panel.orderFrontRegardless()

            NSAnimationContext.runAnimationGroup { animationContext in
                animationContext.duration = DS.Motion.micro
                animationContext.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
                panel.animator().setFrame(expandedPanelFrame, display: true)
            }
        } else {
            panel.alphaValue = 1
            if intent.requestsKeyboardFocus {
                panel.makeKeyAndOrderFront(nil)
            }
            panel.orderFrontRegardless()
        }
        updateNotchConversationVisibility()
        if panel.isVisible { companionManager.chatSession.conversationPanelDidShow(intent) }
        panelShownAt = Date()
        installClickOutsideMonitor()
        resetExplanationAutoCloseAfterInteraction()
    }

    private func hidePanel(intent: PaceExplanationDismissalIntent = .automatic) {
        pendingOutsideDismissalID = nil
        companionManager.handleExplanationDismissal(intent)
        let wasVisible = isPanelPresented
        surfaceModel.presentation = .hidden
        guard let panel, wasVisible else {
            removeClickOutsideMonitor()
            updateNotchConversationVisibility()
            return
        }
        visibilityAnimationGeneration += 1
        let animationGeneration = visibilityAnimationGeneration
        removeClickOutsideMonitor()
        guard !shouldReducePanelMotion() else {
            panel.orderOut(nil)
            updateNotchConversationVisibility()
            return
        }
        NSAnimationContext.runAnimationGroup { animationContext in
            animationContext.duration = DS.Motion.micro
            animationContext.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1, 0.32, 1)
            panel.animator().setFrame(surfaceModel.placement.collapsedFrame, display: true)
        } completionHandler: { [weak self, weak panel] in
            Task { @MainActor in
                guard let self, let panel,
                    self.visibilityAnimationGeneration == animationGeneration,
                    !self.isPanelPresented
                else { return }
                panel.orderOut(nil)
                self.updateNotchConversationVisibility()
            }
        }
    }

    private func createPanel() {
        let hostingView = NSHostingView(
            rootView: PaceConversationPanelSurface(
                companionManager: companionManager,
                chatSession: companionManager.chatSession,
                surfaceModel: surfaceModel,
                companionControlCenter: companionManager.companionControlCenter,
                usesChatPanelAsPrimarySurface: usesChatPanelAsPrimarySurface))
        hostingView.sizingOptions = []
        hostingView.frame = NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight)
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = .clear

        let menuBarPanel = PaceConversationPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        menuBarPanel.isFloatingPanel = true
        menuBarPanel.level = .floating
        menuBarPanel.isOpaque = false
        menuBarPanel.backgroundColor = .clear
        menuBarPanel.hasShadow = false
        menuBarPanel.hidesOnDeactivate = false
        menuBarPanel.isExcludedFromWindowsMenu = true
        menuBarPanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .canJoinAllApplications]
        menuBarPanel.isMovableByWindowBackground = false
        menuBarPanel.titleVisibility = .hidden
        menuBarPanel.titlebarAppearsTransparent = true

        menuBarPanel.contentView = hostingView
        menuBarPanel.identifier = PaceExplanationAutoClose.windowIdentifier
        panel = menuBarPanel
    }

    func handleExplanationVoiceStateChange(_ voiceState: CompanionVoiceState) {
        explanationAutoCloseTask?.cancel()
        explanationAutoCloseGeneration += 1
        explanationAutoCloseIsArmed = voiceState == .idle
        if voiceState == .idle {
            if explanationInteractionMonitor == nil {
                // Only observe input delivered to Pace's explanation windows.
                // Other apps keep their normal input path and never reset this timer.
                explanationInteractionMonitor = NSEvent.addLocalMonitorForEvents(
                    matching: [.leftMouseDown, .rightMouseDown, .leftMouseDragged, .scrollWheel, .keyDown]
                ) { [weak self] event in
                    if event.window?.identifier == PaceExplanationAutoClose.windowIdentifier {
                        self?.resetExplanationAutoCloseAfterInteraction()
                    }
                    return event
                }
            }
            resetExplanationAutoCloseAfterInteraction()
        } else {
            removeExplanationInteractionMonitor()
        }
    }

    func resetExplanationAutoCloseAfterInteraction() {
        guard explanationAutoCloseIsArmed else { return }
        explanationAutoCloseTask?.cancel()
        explanationAutoCloseGeneration += 1
        let generation = explanationAutoCloseGeneration
        let waitForExplanationAutoClose = waitForExplanationAutoClose
        explanationAutoCloseTask = Task { [weak self] in
            do {
                // Some planner paths return to idle before the audio queue drains.
                while self?.companionManager.voiceState == .idle,
                    self?.companionManager.ttsClient.isPlaying == true
                {
                    try await waitForExplanationAutoClose(.milliseconds(200))
                    guard !Task.isCancelled else { return }
                }
                guard !Task.isCancelled, self?.companionManager.voiceState == .idle else { return }
                try await waitForExplanationAutoClose(PaceExplanationAutoClose.delay)
                guard !Task.isCancelled, let self,
                    generation == explanationAutoCloseGeneration,
                    companionManager.voiceState == .idle,
                    companionManager.currentTurnHUDState.status != .failed
                else { return }
                let isEditingConversation = presentation.composerFocusRequestID != nil || panel?.isKeyWindow == true
                let hasProtectedDraft =
                    isEditingConversation
                    && !companionManager.chatSession.draftMessageText.trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty
                if companionManager.ttsClient.isPlaying
                    || hasProtectedDraft
                    || NSApp.modalWindow != nil
                {
                    resetExplanationAutoCloseAfterInteraction()
                    return
                }
                if case .generating = companionManager.imageOverlayController.state {
                    resetExplanationAutoCloseAfterInteraction()
                    return
                }
                explanationAutoCloseIsArmed = false
                removeExplanationInteractionMonitor()
                hidePanel()
                companionManager.diagramOverlayController.dismiss()
                companionManager.imageOverlayController.dismiss()
            } catch {
                // A new turn or interaction replaces the previous countdown.
            }
        }
    }

    private func removeExplanationInteractionMonitor() {
        if let explanationInteractionMonitor { NSEvent.removeMonitor(explanationInteractionMonitor) }
        explanationInteractionMonitor = nil
    }

    private func positionPanelBelowAnchor(updatesUnchangedFrame: Bool = false) {
        guard let panel else { return }
        let placement: PaceConversationPanelPlacement
        if let panelPlacementResolver {
            guard let resolvedPlacement = panelPlacementResolver(activeDisplayCoordinator.route) else { return }
            placement = resolvedPlacement
        } else {
            guard let targetScreen = activeDisplayCoordinator.targetScreen else { return }
            if let anchorFrame = panelAnchorFrameOverride,
                !targetScreen.frame.contains(CGPoint(x: anchorFrame.midX, y: anchorFrame.midY))
            {
                panelAnchorFrameOverride = nil
            }
            guard let anchorFrame = panelAnchorFrameOverride ?? defaultMenuBarAnchorFrame() else { return }
            let notchGeometry = PaceLivingNotchScreenGeometryResolver.geometry(for: targetScreen, displayMode: .hover)
            placement = PaceConversationPanelPlacement.resolve(
                notchGeometry: notchGeometry,
                anchorFrame: anchorFrame,
                screenFrame: targetScreen.frame,
                contentSize: CGSize(width: panelWidth, height: panelHeight),
                notchContentSize: usesChatPanelAsPrimarySurface
                    ? CGSize(width: 320, height: panelHeight)
                    : CGSize(width: PaceQuickPanelMetrics.width, height: PaceQuickPanelMetrics.seamlessContentHeight))
        }
        let placementChanged = surfaceModel.placement != placement
        if placementChanged { surfaceModel.placement = placement }
        let notchGeometry: PaceLivingNotchGeometry?
        if case .physicalNotch(let geometry) = placement { notchGeometry = geometry } else { notchGeometry = nil }
        if case .physicalNotch = surfaceModel.placement {
            panel.preservesPhysicalNotchAnchor = true
        } else {
            panel.preservesPhysicalNotchAnchor = false
        }
        if let notchGeometry,
            !PaceMenuBarOccupancyMonitor.shared.occupancy.overlaps(
                surfaceModel.placement.frame, housingFrame: notchGeometry.physicalHousingFrame)
        {
            panel.level = PaceWindowLayering.livingNotch
        } else {
            // Preserve the camera anchor, but let native menus own their row when crowded.
            panel.level = .floating
        }
        if placementChanged || updatesUnchangedFrame {
            panel.setFrame(placement.frame, display: true)
        }
    }

    private func repositionVisiblePanel(reassertPresentation: Bool = false) {
        guard isPanelPresented, pendingOutsideDismissalID == nil else { return }
        positionPanelBelowAnchor()
        if reassertPresentation { panel?.orderFrontRegardless() }
        updateNotchConversationVisibility()
    }

    private func updateNotchConversationVisibility() {
        let isNotchConversationVisible: Bool
        if case .physicalNotch = surfaceModel.placement {
            isNotchConversationVisible = panel?.isVisible == true
        } else {
            isNotchConversationVisible = false
        }
        NotificationCenter.default.post(
            name: .paceNotchConversationVisibilityChanged, object: nil,
            userInfo: ["isVisible": isNotchConversationVisible])
    }

    private func defaultMenuBarAnchorFrame() -> NSRect? {
        guard let screen = activeDisplayCoordinator.targetScreen else { return nil }
        if let livingNotchGeometry = PaceLivingNotchScreenGeometryResolver.geometry(
            for: screen, displayMode: .active
        ) {
            return livingNotchGeometry.presentationFrame
        }

        let menuBarHeight = max(screen.frame.maxY - screen.visibleFrame.maxY, 1)
        return NSRect(
            x: screen.frame.midX,
            y: screen.frame.maxY - menuBarHeight,
            width: 0,
            height: menuBarHeight
        )
    }

    // MARK: - Click Outside Dismissal

    /// Installs a global event monitor that hides the panel when the user clicks
    /// anywhere outside it — the same transient dismissal behavior as NSPopover.
    /// Uses a short delay so that system permission dialogs (triggered by Grant
    /// buttons in the panel) don't immediately dismiss the panel when they appear.
    private func installClickOutsideMonitor() {
        removeClickOutsideMonitor()

        // Global monitor: clicks that land in OTHER apps.
        clickOutsideMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            self?.dismissPanelIfClickIsOutside()
        }

        // Local monitor: clicks that land in OUR OWN other windows — most
        // importantly the Settings window. A global monitor never sees these
        // (they're same-process events), so without this the panel stays open
        // when you click the Settings window. Returns the event unchanged so
        // the clicked control still works.
        localClickOutsideMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self else { return event }
            if let panel = self.panel, event.window === panel {
                self.pendingOutsideDismissalID = nil
            } else if event.type != .keyDown {
                self.dismissPanelIfClickIsOutside()
            }
            return event
        }
    }

    /// Hides the panel when a click lands outside its frame. Shared by the
    /// global (other-app) and local (own-window, e.g. Settings) monitors.
    func dismissPanelIfClickIsOutside(at clickLocation: CGPoint = NSEvent.mouseLocation, currentDate: Date = Date()) {
        guard let panel else { return }
        // Grace window: ignore the click/gesture that just opened the panel
        // (tapping the mascot is outside the panel frame, so without this it
        // would immediately re-close — the open/close flicker).
        if let panelShownAt, currentDate.timeIntervalSince(panelShownAt) < 0.45 {
            return
        }
        if panel.frame.contains(clickLocation) {
            pendingOutsideDismissalID = nil
            return
        }
        // Small delay so a Grant button inside the panel that spawns a system
        // permission dialog doesn't race the dismissal. Clicks inside the
        // panel already returned above; anything here is genuinely outside,
        // so dismiss like NSPopover.
        let dismissalGeneration = visibilityAnimationGeneration
        let dismissalID = UUID()
        pendingOutsideDismissalID = dismissalID
        scheduleOutsideClickDismissal { [weak self, weak panel] in
            guard let self, let panel, panel.isVisible, self.isPanelPresented,
                self.pendingOutsideDismissalID == dismissalID,
                self.visibilityAnimationGeneration == dismissalGeneration
            else { return }
            self.hidePanel()
        }
    }

    private func removeClickOutsideMonitor() {
        if let monitor = clickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            clickOutsideMonitor = nil
        }
        if let monitor = localClickOutsideMonitor {
            NSEvent.removeMonitor(monitor)
            localClickOutsideMonitor = nil
        }
    }
}
