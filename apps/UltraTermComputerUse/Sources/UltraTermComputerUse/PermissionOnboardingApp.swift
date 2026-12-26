import AppKit
import ApplicationServices
import UltraTermComputerUseKit
import QuartzCore

@MainActor
enum PermissionOnboardingApp {
    private static var presentedWindowController: PermissionWindowController?

    static func launch() {
        guard !PermissionDiagnostics.current().allGranted else {
            return
        }

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.applicationIconImage = Branding.makeAppIconImage(size: 256)

        let delegate = PermissionOnboardingAppDelegate()
        application.delegate = delegate
        application.run()
    }

    static func present(terminateOnCompletion: Bool = true) {
        guard !PermissionDiagnostics.current().allGranted else {
            return
        }

        let application = NSApplication.shared
        application.setActivationPolicy(.accessory)
        application.applicationIconImage = Branding.makeAppIconImage(size: 256)

        let controller = PermissionWindowController(terminateOnCompletion: terminateOnCompletion)
        presentedWindowController = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class PermissionOnboardingAppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: PermissionWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let controller = PermissionWindowController()
        windowController = controller
        controller.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@MainActor
final class PermissionWindowController: NSWindowController {
    private let contentController = PermissionContentController()
    private lazy var accessoryPanelController = PermissionAccessoryPanelController { [weak self] in
        self?.handleAccessoryPanelBack()
    }
    private let terminateOnCompletion: Bool

    init(terminateOnCompletion: Bool = true) {
        self.terminateOnCompletion = terminateOnCompletion

        let window = NSWindow(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: PermissionOnboardingLayout.windowWidth,
                height: PermissionOnboardingLayout.windowHeight
            ),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )

        window.title = PermissionSupport.currentBundleDisplayName()
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)

        contentViewController = contentController
        contentController.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
extension PermissionWindowController: PermissionContentControllerDelegate {
    func permissionContentController(
        _ controller: PermissionContentController,
        didRequestPermission permission: SystemPermissionKind,
        sourceFrameInScreen: CGRect?
    ) {
        if permission == .accessibility {
            PermissionSupport.requestAccessibilityPrompt()
        }

        PermissionSupport.openSystemSettings(for: permission)
        accessoryPanelController.show(for: permission, sourceFrameInScreen: sourceFrameInScreen)
        contentController.setActiveGuidance(permission)
    }

    func permissionContentControllerDidResolveGuidance(_ controller: PermissionContentController) {
        accessoryPanelController.hide()
    }

    func permissionContentControllerDidRequestRelaunch(_ controller: PermissionContentController) {
        accessoryPanelController.hide()
        relaunchCurrentAppBundle()
    }

    func permissionContentControllerDidCompleteAllPermissions(_ controller: PermissionContentController) {
        accessoryPanelController.hide()
        close()
        if terminateOnCompletion {
            NSApp.terminate(nil)
        }
    }

    private func handleAccessoryPanelBack() {
        accessoryPanelController.hide()
        contentController.setActiveGuidance(nil)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func relaunchCurrentAppBundle() {
        guard let appURL = PermissionSupport.currentAppBundleURL() else {
            return
        }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, _ in }
        NSApp.terminate(nil)
    }
}

@MainActor
protocol PermissionContentControllerDelegate: AnyObject {
    func permissionContentController(
        _ controller: PermissionContentController,
        didRequestPermission permission: SystemPermissionKind,
        sourceFrameInScreen: CGRect?
    )
    func permissionContentControllerDidResolveGuidance(_ controller: PermissionContentController)
    func permissionContentControllerDidRequestRelaunch(_ controller: PermissionContentController)
    func permissionContentControllerDidCompleteAllPermissions(_ controller: PermissionContentController)
}

private enum PermissionOnboardingLayout {
    static let windowWidth: CGFloat = 880
    static let windowHeight: CGFloat = 648
    static let outerHorizontalInset: CGFloat = 48
    static let outerTopInset: CGFloat = 40
    static let outerBottomInset: CGFloat = 32
    static let headerIconSize: CGFloat = 96
    static let cardWidth: CGFloat = 744
    static let cardHeight: CGFloat = 106
    static let cardCornerRadius: CGFloat = 24
    static let cardHorizontalInset: CGFloat = 20
    static let cardVerticalInset: CGFloat = 18
    static let cardIconSize: CGFloat = 54
    static let actionButtonWidth: CGFloat = 104
    static let actionButtonHeight: CGFloat = 44
}

@MainActor
final class PermissionContentController: NSViewController {
    weak var delegate: PermissionContentControllerDelegate?

    private let backgroundView = GradientBackgroundView()
    private let stackView = NSStackView()
    private let iconView = AppGlyphView()
    private let titleLabel = NSTextField(labelWithString: "Enable \(PermissionSupport.currentBundleDisplayName())")
    private let subtitleLabel = NSTextField(wrappingLabelWithString: "\(PermissionSupport.currentBundleDisplayName()) needs these permissions to use apps on your Mac.\nThese permissions are only used when you ask it to perform tasks.")
    private let cardsContainer = NSStackView()
    private let completionLabel = NSTextField(labelWithString: "All required permissions are enabled.")
    private let refreshTimerInterval: TimeInterval = 0.25
    private let relaunchPromptDelay: TimeInterval = 1.5

    private var activeGuidance: SystemPermissionKind?
    private var refreshTimer: Timer?
    private var diagnostics = PermissionDiagnostics.current()
    private var hasReportedCompletion = false
    private var requestedPermissions: [SystemPermissionKind: Date] = [:]

    override func loadView() {
        view = NSView()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        configureUI()
        refreshUI()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: refreshTimerInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshState()
            }
        }
    }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        refreshTimer?.invalidate()
    }

    func setActiveGuidance(_ permission: SystemPermissionKind?) {
        activeGuidance = permission
        refreshUI()
    }

    private func refreshState() {
        let updated = PermissionDiagnostics.current()
        let previousGuidance = activeGuidance
        let wasAllGranted = diagnostics.allGranted
        diagnostics = updated

        if let activeGuidance, updated.isGranted(activeGuidance) {
            self.activeGuidance = nil
        }

        for permission in SystemPermissionKind.allCases where updated.isGranted(permission) {
            requestedPermissions[permission] = nil
        }

        refreshUI()

        if previousGuidance != nil, activeGuidance == nil {
            delegate?.permissionContentControllerDidResolveGuidance(self)
        }

        if updated.allGranted, !wasAllGranted, !hasReportedCompletion {
            hasReportedCompletion = true
            delegate?.permissionContentControllerDidCompleteAllPermissions(self)
        }
    }

    private func configureUI() {
        view.wantsLayer = true

        backgroundView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backgroundView)

        stackView.orientation = .vertical
        stackView.alignment = .centerX
        stackView.spacing = 12
        stackView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stackView)

        iconView.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = NSFont.systemFont(ofSize: 38, weight: .bold)
        titleLabel.textColor = NSColor(calibratedWhite: 0.96, alpha: 1)
        titleLabel.maximumNumberOfLines = 1
        subtitleLabel.font = NSFont.systemFont(ofSize: 15, weight: .regular)
        subtitleLabel.textColor = NSColor(calibratedWhite: 0.68, alpha: 1)
        subtitleLabel.alignment = .center
        subtitleLabel.maximumNumberOfLines = 2

        cardsContainer.orientation = .vertical
        cardsContainer.alignment = .centerX
        cardsContainer.spacing = 14
        cardsContainer.translatesAutoresizingMaskIntoConstraints = false

        completionLabel.font = NSFont.systemFont(ofSize: 15, weight: .semibold)
        completionLabel.textColor = NSColor(calibratedRed: 0.42, green: 0.86, blue: 0.52, alpha: 1)
        completionLabel.isHidden = true

        stackView.addArrangedSubview(iconView)
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(subtitleLabel)
        stackView.addArrangedSubview(cardsContainer)
        stackView.addArrangedSubview(completionLabel)
        stackView.setCustomSpacing(16, after: iconView)
        stackView.setCustomSpacing(8, after: titleLabel)
        stackView.setCustomSpacing(24, after: subtitleLabel)
        stackView.setCustomSpacing(14, after: cardsContainer)

        NSLayoutConstraint.activate([
            backgroundView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backgroundView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            backgroundView.topAnchor.constraint(equalTo: view.topAnchor),
            backgroundView.bottomAnchor.constraint(equalTo: view.bottomAnchor),

            stackView.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: PermissionOnboardingLayout.outerHorizontalInset),
            stackView.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -PermissionOnboardingLayout.outerHorizontalInset),
            stackView.topAnchor.constraint(equalTo: view.topAnchor, constant: PermissionOnboardingLayout.outerTopInset),
            stackView.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor, constant: -PermissionOnboardingLayout.outerBottomInset),

            iconView.widthAnchor.constraint(equalToConstant: PermissionOnboardingLayout.headerIconSize),
            iconView.heightAnchor.constraint(equalToConstant: PermissionOnboardingLayout.headerIconSize),
            cardsContainer.widthAnchor.constraint(equalToConstant: PermissionOnboardingLayout.cardWidth),
        ])
    }

    private func refreshUI() {
        cardsContainer.arrangedSubviews.forEach { subview in
            cardsContainer.removeArrangedSubview(subview)
            subview.removeFromSuperview()
        }

        let orderedPermissions = SystemPermissionKind.allCases
        for permission in orderedPermissions {
            let restartRequired = restartRequired(for: permission)
            if activeGuidance == permission, !diagnostics.isGranted(permission), !restartRequired {
                let placeholder = GuidancePlaceholderView()
                cardsContainer.addArrangedSubview(placeholder)
                placeholder.widthAnchor.constraint(equalToConstant: PermissionOnboardingLayout.cardWidth).isActive = true
                continue
            }

            let card = PermissionCardView(permission: permission, diagnostics: diagnostics, restartRequired: restartRequired)
            card.onAllow = { [weak self] requestedPermission, sourceFrameInScreen in
                guard let self else {
                    return
                }

                if self.restartRequired(for: requestedPermission) {
                    self.delegate?.permissionContentControllerDidRequestRelaunch(self)
                    return
                }

                self.requestedPermissions[requestedPermission] = Date()
                self.delegate?.permissionContentController(
                    self,
                    didRequestPermission: requestedPermission,
                    sourceFrameInScreen: sourceFrameInScreen
                )
            }
            cardsContainer.addArrangedSubview(card)
            card.widthAnchor.constraint(equalToConstant: PermissionOnboardingLayout.cardWidth).isActive = true
        }

        completionLabel.isHidden = !diagnostics.allGranted
    }

    private func restartRequired(for permission: SystemPermissionKind) -> Bool {
        guard !diagnostics.isGranted(permission), let requestedAt = requestedPermissions[permission] else {
            return false
        }

        return Date().timeIntervalSince(requestedAt) >= relaunchPromptDelay
    }
}

@MainActor
final class PermissionCardView: NSView {
    var onAllow: ((SystemPermissionKind, CGRect?) -> Void)?

    private let permission: SystemPermissionKind
    private let diagnostics: PermissionDiagnostics
    private let restartRequired: Bool
    private weak var actionButton: PrimaryActionButton?

    init(permission: SystemPermissionKind, diagnostics: PermissionDiagnostics, restartRequired: Bool = false) {
        self.permission = permission
        self.diagnostics = diagnostics
        self.restartRequired = restartRequired
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        configure()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    private func configure() {
        wantsLayer = true
        layer?.cornerRadius = PermissionOnboardingLayout.cardCornerRadius
        layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 0.94).cgColor
        layer?.shadowColor = NSColor.black.withAlphaComponent(0.1).cgColor
        layer?.shadowOpacity = 1
        layer?.shadowRadius = 16
        layer?.shadowOffset = CGSize(width: 0, height: -2)

        let content = NSStackView()
        content.orientation = .horizontal
        content.alignment = .centerY
        content.spacing = 16
        content.translatesAutoresizingMaskIntoConstraints = false

        let iconBackground = NSView()
        iconBackground.translatesAutoresizingMaskIntoConstraints = false
        iconBackground.wantsLayer = true
        iconBackground.layer?.cornerRadius = PermissionOnboardingLayout.cardIconSize / 2
        iconBackground.layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1).cgColor
        iconBackground.layer?.borderWidth = 2
        iconBackground.layer?.borderColor = (
            permission == .accessibility
            ? Branding.accent.withAlphaComponent(0.45)
            : NSColor(calibratedWhite: 0.28, alpha: 1)
        ).cgColor

        let icon = NSImageView()
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.contentTintColor = permission == .accessibility ? Branding.accent : NSColor.systemGray
        icon.image = NSImage(systemSymbolName: permission.symbolName, accessibilityDescription: permission.title)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        iconBackground.addSubview(icon)

        let labels = NSStackView()
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2

        let title = NSTextField(labelWithString: permission.title)
        title.font = NSFont.systemFont(ofSize: 20, weight: .bold)
        title.textColor = NSColor(calibratedWhite: 0.96, alpha: 1)

        let subtitle = NSTextField(labelWithString: restartRequired ? "Restart to finish enabling this permission" : permission.subtitle)
        subtitle.font = NSFont.systemFont(ofSize: 14, weight: .regular)
        subtitle.textColor = NSColor(calibratedWhite: 0.68, alpha: 1)

        labels.addArrangedSubview(title)
        labels.addArrangedSubview(subtitle)

        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false

        content.addArrangedSubview(iconBackground)
        content.addArrangedSubview(labels)
        content.addArrangedSubview(spacer)

        if diagnostics.isGranted(permission) {
            let done = StatusChipView(text: "Done", foreground: NSColor(calibratedRed: 0.42, green: 0.86, blue: 0.52, alpha: 1), background: NSColor(calibratedRed: 0.08, green: 0.20, blue: 0.11, alpha: 1))
            content.addArrangedSubview(done)
        } else {
            let button = PrimaryActionButton(title: restartRequired ? "Restart" : "Allow", target: self, action: #selector(handleAllow))
            actionButton = button
            content.addArrangedSubview(button)
            button.widthAnchor.constraint(equalToConstant: PermissionOnboardingLayout.actionButtonWidth).isActive = true
            button.heightAnchor.constraint(equalToConstant: PermissionOnboardingLayout.actionButtonHeight).isActive = true
        }

        addSubview(content)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: PermissionOnboardingLayout.cardHeight),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: PermissionOnboardingLayout.cardHorizontalInset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -PermissionOnboardingLayout.cardHorizontalInset),
            content.topAnchor.constraint(equalTo: topAnchor, constant: PermissionOnboardingLayout.cardVerticalInset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -PermissionOnboardingLayout.cardVerticalInset),

            iconBackground.widthAnchor.constraint(equalToConstant: PermissionOnboardingLayout.cardIconSize),
            iconBackground.heightAnchor.constraint(equalToConstant: PermissionOnboardingLayout.cardIconSize),
            icon.centerXAnchor.constraint(equalTo: iconBackground.centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: iconBackground.centerYAnchor),
            spacer.widthAnchor.constraint(greaterThanOrEqualToConstant: 12),
        ])
    }

    @objc
    private func handleAllow() {
        onAllow?(permission, actionButtonScreenFrame())
    }

    private func actionButtonScreenFrame() -> CGRect? {
        guard let actionButton, let window = actionButton.window else {
            return nil
        }

        let frameInWindow = actionButton.convert(actionButton.bounds, to: nil)
        return window.convertToScreen(frameInWindow)
    }
}

@MainActor
final class GuidancePlaceholderView: NSView {
    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = PermissionOnboardingLayout.cardCornerRadius
        layer?.backgroundColor = NSColor(calibratedWhite: 0.10, alpha: 0.6).cgColor

        let label = NSTextField(labelWithString: "COMPLETE IN SYSTEM SETTINGS")
        label.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        label.textColor = NSColor(calibratedWhite: 0.62, alpha: 1)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 82),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let borderRect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(
            roundedRect: borderRect,
            xRadius: PermissionOnboardingLayout.cardCornerRadius,
            yRadius: PermissionOnboardingLayout.cardCornerRadius
        )
        path.setLineDash([6, 6], count: 2, phase: 0)
        path.lineWidth = 1.5
        NSColor(calibratedWhite: 0.30, alpha: 1).setStroke()
        path.stroke()
    }
}

@MainActor
final class PermissionAccessoryPanelController {
    private let onBack: () -> Void
    private let windowContextProvider: () -> SystemSettingsWindowContext?
    private let animationTimeProvider: () -> CFTimeInterval
    private let trackingInterval: TimeInterval = 0.15
    private let launchAnimationDuration: TimeInterval = 0.72
    private let launchAnimationResponse = 0.72
    private let launchAnimationDampingFraction = 1.0
    private let launchInitialAlpha: CGFloat = 0.9
    private var panel: NSPanel?
    private var currentPermission: SystemPermissionKind?
    private var workspaceObserver: NSObjectProtocol?
    private var globalDragMonitor: Any?
    private var localDragMonitor: Any?
    private var orderedWindowNumber: Int?
    private var trackingTimer: Timer?
    private var pendingSourceFrameInScreen: CGRect?
    private var didPresentCurrentPanel = false
    private var launchDisplayLink: CADisplayLink?
    private var launchStartTime: CFTimeInterval = 0
    private var launchFromFrame = NSRect.zero
    private var launchToFrame = NSRect.zero
    private var isAnimatingLaunch = false
    private var launchSettleGeneration = 0

    private enum Layout {
        static let panelWidth: CGFloat = 530
        static let panelHeight: CGFloat = 109
        static let screenHorizontalInset: CGFloat = 16
        static let screenBottomInset: CGFloat = 12
        static let windowBottomOverlap: CGFloat = 6
        static let contentLeadingInset: CGFloat = 26
        static let contentTrailingInset: CGFloat = 28
        static let sidebarWidthRatio: CGFloat = 0.29
        static let sidebarWidthMin: CGFloat = 214
        static let sidebarWidthMax: CGFloat = 272
    }

    struct SystemSettingsWindowContext {
        let bounds: CGRect
        let windowNumber: Int
        let permissionListFrame: CGRect?

        init(bounds: CGRect, windowNumber: Int, permissionListFrame: CGRect? = nil) {
            self.bounds = bounds
            self.windowNumber = windowNumber
            self.permissionListFrame = permissionListFrame
        }
    }

    init(
        onBack: @escaping () -> Void,
        windowContextProvider: (() -> SystemSettingsWindowContext?)? = nil,
        animationTimeProvider: @escaping () -> CFTimeInterval = CACurrentMediaTime
    ) {
        self.onBack = onBack
        let reader = PermissionSettingsWindowReader()
        self.windowContextProvider = windowContextProvider ?? { reader.context() }
        self.animationTimeProvider = animationTimeProvider
    }

    func show(for permission: SystemPermissionKind, sourceFrameInScreen: CGRect?) {
        currentPermission = permission
        pendingSourceFrameInScreen = sourceFrameInScreen
        didPresentCurrentPanel = false

        let panel = panel ?? makePanel()
        self.panel = panel

        if let contentView = panel.contentView as? PermissionAccessoryPanelView {
            contentView.configure(permission: permission)
        }

        installObserversIfNeeded()
        startTrackingTimer()
        updatePanelVisibility()
    }

    func hide() {
        stopLaunchAnimation()
        stopTrackingTimer()
        removeObservers()
        panel?.orderOut(nil)
        panel?.alphaValue = 1
        currentPermission = nil
        orderedWindowNumber = nil
        pendingSourceFrameInScreen = nil
        didPresentCurrentPanel = false
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Layout.panelWidth, height: Layout.panelHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isOpaque = false
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .fullScreenAuxiliary]
        panel.animationBehavior = .none
        panel.contentView = PermissionAccessoryPanelView(onBack: onBack)
        return panel
    }

    private func installObserversIfNeeded() {
        if workspaceObserver == nil {
            workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.updatePanelVisibility()
                    self?.refreshPosition()
                }
            }
        }

        if globalDragMonitor == nil {
            globalDragMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshPosition()
                }
            }
        }

        if localDragMonitor == nil {
            localDragMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
                Task { @MainActor [weak self] in
                    self?.refreshPosition()
                }
                return event
            }
        }
    }

    private func removeObservers() {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            self.workspaceObserver = nil
        }

        if let globalDragMonitor {
            NSEvent.removeMonitor(globalDragMonitor)
            self.globalDragMonitor = nil
        }

        if let localDragMonitor {
            NSEvent.removeMonitor(localDragMonitor)
            self.localDragMonitor = nil
        }
    }

    private func startTrackingTimer() {
        stopTrackingTimer()
        let timer = Timer(timeInterval: trackingInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh()
            }
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        trackingTimer = timer
    }

    private func stopTrackingTimer() {
        trackingTimer?.invalidate()
        trackingTimer = nil
    }

    func refresh() {
        updatePanelVisibility()
        refreshPosition()
    }

    private func refreshPosition() {
        guard let panel, currentPermission != nil, panel.isVisible,
              let windowContext = windowContextProvider() else {
            return
        }

        position(panel: panel, windowContext: windowContext)
    }

    private func updatePanelVisibility() {
        guard let panel, currentPermission != nil else {
            return
        }

        guard let windowContext = windowContextProvider() else {
            stopLaunchAnimation()
            panel.orderOut(nil)
            return
        }

        let panelWasVisible = panel.isVisible

        if didPresentCurrentPanel == false {
            presentPanel(
                panel: panel,
                from: pendingSourceFrameInScreen,
                relativeTo: windowContext
            )
            didPresentCurrentPanel = true
        } else {
            let previousOrderedWindowNumber = orderedWindowNumber
            orderedWindowNumber = windowContext.windowNumber
            position(panel: panel, windowContext: windowContext)
            if !isAnimatingLaunch {
                panel.alphaValue = 1
            }
            if previousOrderedWindowNumber != windowContext.windowNumber || panelWasVisible == false {
                panel.order(.above, relativeTo: windowContext.windowNumber)
            }
        }

    }

    private func position(panel: NSPanel, windowContext: SystemSettingsWindowContext) {
        guard let origin = preferredPanelOrigin(
            for: panelSize(for: windowContext),
            windowContext: windowContext
        ) else {
            return
        }

        if isAnimatingLaunch {
            launchToFrame = NSRect(origin: origin, size: panelSize(for: windowContext))
            return
        }

        // A hidden panel may retain an interrupted animation's smaller frame.
        let targetFrame = NSRect(origin: origin, size: panelSize(for: windowContext))
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
        }
    }

    private func presentPanel(
        panel: NSPanel,
        from sourceFrameInScreen: CGRect?,
        relativeTo windowContext: SystemSettingsWindowContext
    ) {
        guard let targetOrigin = preferredPanelOrigin(
            for: panelSize(for: windowContext),
            windowContext: windowContext
        ) else {
            return
        }

        let targetFrame = NSRect(origin: targetOrigin, size: panelSize(for: windowContext))
        orderedWindowNumber = windowContext.windowNumber

        guard let sourceFrameInScreen, sourceFrameInScreen.isEmpty == false else {
            stopLaunchAnimation()
            panel.alphaValue = 1
            panel.setFrame(targetFrame, display: false)
            panel.order(.above, relativeTo: windowContext.windowNumber)
            return
        }

        stopLaunchAnimation()
        isAnimatingLaunch = true
        launchFromFrame = sourceFrameInScreen
        launchToFrame = targetFrame
        launchStartTime = animationTimeProvider()
        launchSettleGeneration += 1

        panel.alphaValue = launchInitialAlpha
        panel.setFrame(sourceFrameInScreen, display: false)
        panel.order(.above, relativeTo: windowContext.windowNumber)
        stepLaunchAnimation()

        let displayLink = panel.displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        displayLink.add(to: .main, forMode: .common)
        launchDisplayLink = displayLink
        scheduleLaunchSettlePasses(for: launchSettleGeneration)
    }

    @objc
    private func displayLinkDidFire(_ displayLink: CADisplayLink) {
        stepLaunchAnimation()
    }

    func stepLaunchAnimation() {
        guard let panel else {
            stopLaunchAnimation()
            return
        }

        let elapsed = max(0, animationTimeProvider() - launchStartTime)
        if elapsed >= launchAnimationDuration {
            isAnimatingLaunch = false
            stopLaunchAnimation()
            panel.alphaValue = 1
            updateLaunchTargetFrameIfNeeded()
            panel.setFrame(launchToFrame, display: true)
            if let orderedWindowNumber {
                panel.order(.above, relativeTo: orderedWindowNumber)
            }
            return
        }

        let progress = springProgress(at: elapsed)
        panel.alphaValue = launchInitialAlpha + ((1 - launchInitialAlpha) * progress)
        panel.setFrame(curvedFrame(from: launchFromFrame, to: launchToFrame, progress: progress), display: true)
        if let orderedWindowNumber {
            panel.order(.above, relativeTo: orderedWindowNumber)
        }
    }

    private func stopLaunchAnimation() {
        isAnimatingLaunch = false
        launchDisplayLink?.invalidate()
        launchDisplayLink = nil
    }

    private func updateLaunchTargetFrameIfNeeded() {
        guard
            let windowContext = windowContextProvider(),
            let origin = preferredPanelOrigin(for: panelSize(for: windowContext), windowContext: windowContext)
        else {
            return
        }

        orderedWindowNumber = windowContext.windowNumber
        launchToFrame = NSRect(origin: origin, size: panelSize(for: windowContext))
    }

    private func scheduleLaunchSettlePasses(for generation: Int) {
        let delays: [TimeInterval] = [0.18, 0.42, 0.84, 1.2]

        for delay in delays {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, self.currentPermission != nil, self.launchSettleGeneration == generation else {
                        return
                    }
                    self.updatePanelVisibility()
                    self.refreshPosition()
                }
            }
        }
    }

    private func springProgress(at elapsed: TimeInterval) -> CGFloat {
        let omega = (2 * Double.pi) / launchAnimationResponse
        let t = max(0, elapsed)
        let progress: Double

        if abs(launchAnimationDampingFraction - 1) < 0.0001 {
            progress = 1 - exp(-omega * t) * (1 + (omega * t))
        } else {
            progress = min(1, t / launchAnimationDuration)
        }

        return min(max(progress, 0), 1)
    }

    private func curvedFrame(from: NSRect, to: NSRect, progress: CGFloat) -> NSRect {
        let size = NSSize(
            width: from.size.width + ((to.size.width - from.size.width) * progress),
            height: from.size.height + ((to.size.height - from.size.height) * progress)
        )

        let startCenter = CGPoint(x: from.midX, y: from.midY)
        let endCenter = CGPoint(x: to.midX, y: to.midY)
        let midPoint = CGPoint(
            x: (startCenter.x + endCenter.x) * 0.5,
            y: max(startCenter.y, endCenter.y)
        )
        let distance = hypot(endCenter.x - startCenter.x, endCenter.y - startCenter.y)
        let lift = min(140, max(44, distance * 0.18))
        let controlPoint = CGPoint(x: midPoint.x, y: midPoint.y + lift)
        let inverse = 1 - progress
        let center = CGPoint(
            x: (inverse * inverse * startCenter.x) + (2 * inverse * progress * controlPoint.x) + (progress * progress * endCenter.x),
            y: (inverse * inverse * startCenter.y) + (2 * inverse * progress * controlPoint.y) + (progress * progress * endCenter.y)
        )

        return NSRect(
            x: center.x - (size.width * 0.5),
            y: center.y - (size.height * 0.5),
            width: size.width,
            height: size.height
        )
    }

    private func panelSize(for context: SystemSettingsWindowContext) -> CGSize {
        CGSize(width: min(Layout.panelWidth, context.permissionListFrame?.width ?? Layout.panelWidth), height: Layout.panelHeight)
    }

    private func preferredPanelOrigin(
        for panelSize: CGSize,
        windowContext: SystemSettingsWindowContext
    ) -> CGPoint? {
        let referenceRect = windowContext.permissionListFrame ?? windowContext.bounds
        let visibleFrame = targetVisibleScreenFrame(for: referenceRect) ?? windowContext.bounds
        let trackRect = windowContext.permissionListFrame ?? systemSettingsContentTrackRect(in: windowContext.bounds)
        let x = clamp(
            trackRect.midX - (panelSize.width / 2),
            lower: visibleFrame.minX + Layout.screenHorizontalInset,
            upper: visibleFrame.maxX - panelSize.width - Layout.screenHorizontalInset
        )
        let edgeOffset = windowContext.permissionListFrame == nil ? Layout.windowBottomOverlap : -8
        let desiredY = referenceRect.minY - panelSize.height + edgeOffset
        let y = max(
            visibleFrame.minY + Layout.screenBottomInset,
            desiredY
        )
        return CGPoint(x: x, y: y)
    }

    private func systemSettingsContentTrackRect(in windowBounds: CGRect) -> CGRect {
        // Fallback when Accessibility cannot provide the list controls.
        let sidebarWidth = clamp(
            windowBounds.width * Layout.sidebarWidthRatio,
            lower: Layout.sidebarWidthMin,
            upper: Layout.sidebarWidthMax
        )
        let contentMinX = min(
            windowBounds.maxX - Layout.contentTrailingInset - 1,
            windowBounds.minX + sidebarWidth + Layout.contentLeadingInset
        )
        let contentMaxX = max(contentMinX + 1, windowBounds.maxX - Layout.contentTrailingInset)
        return CGRect(
            x: contentMinX,
            y: windowBounds.minY,
            width: contentMaxX - contentMinX,
            height: windowBounds.height
        )
    }

    private func targetVisibleScreenFrame(for rect: CGRect) -> CGRect? {
        NSScreen.screens.filter { $0.visibleFrame.intersects(rect) }.max {
            let left = $0.visibleFrame.intersection(rect)
            let right = $1.visibleFrame.intersection(rect)
            return left.width * left.height < right.width * right.height
        }?.visibleFrame
    }

    private func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
        guard lower <= upper else {
            return lower
        }

        return min(max(value, lower), upper)
    }
}

@MainActor
final class PermissionAccessoryPanelView: NSView {
    private let onBack: () -> Void
    private let instructionLabel = NSTextField(labelWithString: "")
    private let dragTileView = DraggableAppTileView()

    init(onBack: @escaping () -> Void) {
        self.onBack = onBack
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setup()
    }

    private func setup() {
        let materialView = NSVisualEffectView()
        materialView.translatesAutoresizingMaskIntoConstraints = false
        materialView.material = .popover
        materialView.blendingMode = .behindWindow
        materialView.state = .active
        materialView.wantsLayer = true
        materialView.layer?.cornerRadius = 20
        materialView.layer?.masksToBounds = true
        materialView.layer?.borderWidth = 0.5
        materialView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.18).cgColor
        addSubview(materialView)

        let tintView = NSView()
        tintView.translatesAutoresizingMaskIntoConstraints = false
        tintView.wantsLayer = true
        tintView.layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.8).cgColor
        materialView.addSubview(tintView)

        let backChrome = NSView()
        backChrome.translatesAutoresizingMaskIntoConstraints = false
        backChrome.wantsLayer = true
        backChrome.layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.95).cgColor
        backChrome.layer?.cornerRadius = 16
        materialView.addSubview(backChrome)

        let backButton = AccessoryBackButton(target: self, action: #selector(handleBack))
        backChrome.addSubview(backButton)

        let arrow = NSImageView()
        arrow.translatesAutoresizingMaskIntoConstraints = false
        arrow.image = NSImage(systemSymbolName: "arrow.up", accessibilityDescription: "Drag upward")
        arrow.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 26, weight: .bold)
        arrow.contentTintColor = Branding.accent

        instructionLabel.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        instructionLabel.textColor = NSColor(calibratedWhite: 0.68, alpha: 1)
        instructionLabel.translatesAutoresizingMaskIntoConstraints = false
        instructionLabel.lineBreakMode = .byTruncatingTail
        instructionLabel.maximumNumberOfLines = 1
        instructionLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        dragTileView.translatesAutoresizingMaskIntoConstraints = false

        materialView.addSubview(arrow)
        materialView.addSubview(instructionLabel)
        materialView.addSubview(dragTileView)

        NSLayoutConstraint.activate([
            materialView.leadingAnchor.constraint(equalTo: leadingAnchor),
            materialView.trailingAnchor.constraint(equalTo: trailingAnchor),
            materialView.topAnchor.constraint(equalTo: topAnchor),
            materialView.bottomAnchor.constraint(equalTo: bottomAnchor),

            tintView.leadingAnchor.constraint(equalTo: materialView.leadingAnchor),
            tintView.trailingAnchor.constraint(equalTo: materialView.trailingAnchor),
            tintView.topAnchor.constraint(equalTo: materialView.topAnchor),
            tintView.bottomAnchor.constraint(equalTo: materialView.bottomAnchor),

            backChrome.leadingAnchor.constraint(equalTo: materialView.leadingAnchor, constant: 18),
            backChrome.topAnchor.constraint(equalTo: materialView.topAnchor, constant: 52),
            backChrome.widthAnchor.constraint(equalToConstant: 32),
            backChrome.heightAnchor.constraint(equalToConstant: 32),

            backButton.centerXAnchor.constraint(equalTo: backChrome.centerXAnchor),
            backButton.centerYAnchor.constraint(equalTo: backChrome.centerYAnchor),
            backButton.widthAnchor.constraint(equalToConstant: 14),
            backButton.heightAnchor.constraint(equalToConstant: 14),

            arrow.leadingAnchor.constraint(equalTo: materialView.leadingAnchor, constant: 35),
            arrow.topAnchor.constraint(equalTo: materialView.topAnchor, constant: 10),
            arrow.widthAnchor.constraint(equalToConstant: 28),
            arrow.heightAnchor.constraint(equalToConstant: 28),

            instructionLabel.leadingAnchor.constraint(equalTo: arrow.trailingAnchor, constant: 10),
            instructionLabel.centerYAnchor.constraint(equalTo: arrow.centerYAnchor),
            instructionLabel.trailingAnchor.constraint(equalTo: materialView.trailingAnchor, constant: -22),

            dragTileView.leadingAnchor.constraint(equalTo: materialView.leadingAnchor, constant: 64),
            dragTileView.trailingAnchor.constraint(equalTo: materialView.trailingAnchor, constant: -21),
            dragTileView.topAnchor.constraint(equalTo: materialView.topAnchor, constant: 47),
            dragTileView.heightAnchor.constraint(equalToConstant: 43)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func configure(permission: SystemPermissionKind) {
        instructionLabel.stringValue = permission.dragInstruction
    }

    @objc
    private func handleBack() {
        onBack()
    }
}

@MainActor
final class DraggableAppTileView: NSView, NSDraggingSource {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.backgroundColor = NSColor(calibratedWhite: 0.14, alpha: 1).cgColor
        layer?.borderWidth = 1
        layer?.borderColor = NSColor(calibratedWhite: 0.28, alpha: 1).cgColor
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let iconRect = CGRect(x: 12, y: 8, width: 28, height: 28)
        let icon = currentIcon()
        icon.draw(in: iconRect)

        let title = currentTitle()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor(calibratedWhite: 0.92, alpha: 1),
        ]
        title.draw(at: CGPoint(x: 52, y: 12), withAttributes: attributes)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let bundleURL = PermissionSupport.currentAppBundleURL() else {
            NSSound.beep()
            return
        }

        let draggingItem = NSDraggingItem(pasteboardWriter: bundleURL as NSURL)
        draggingItem.setDraggingFrame(bounds, contents: snapshotImage())
        let session = beginDraggingSession(with: [draggingItem], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    private func currentIcon() -> NSImage {
        if let bundleURL = PermissionSupport.currentAppBundleURL() {
            if let bundle = Bundle(url: bundleURL),
               PermissionSupport.isUltraTermComputerUseBundleIdentifier(bundle.bundleIdentifier)
            {
                return Branding.makeAppIconImage(size: 128)
            }

            return NSWorkspace.shared.icon(forFile: bundleURL.path)
        }

        return Branding.makeAppIconImage(size: 128)
    }

    private func currentTitle() -> String {
        if let bundleURL = PermissionSupport.currentAppBundleURL() {
            if let bundle = Bundle(url: bundleURL) {
                let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                let bundleName = bundle.object(forInfoDictionaryKey: kCFBundleNameKey as String) as? String
                return displayName ?? bundleName ?? PermissionSupport.bundleDisplayName
            }

            return PermissionSupport.bundleDisplayName
        }

        return PermissionSupport.bundleDisplayName
    }

    private func snapshotImage() -> NSImage {
        let bitmap = bitmapImageRepForCachingDisplay(in: bounds) ?? NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width), pixelsHigh: Int(bounds.height), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        cacheDisplay(in: bounds, to: bitmap)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(bitmap)
        return image
    }
}

@MainActor
enum Branding {
    static let accent = NSColor(srgbRed: 1, green: 40 / 255, blue: 26 / 255, alpha: 1)

    static func makeAppIconImage(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        drawIcon(pixels: size)
        image.unlockFocus()
        return image
    }
}

// ICON-BEGIN
// Generated by scripts/render-icon.cl; edit the display list there.
private struct IconLayer {
    let shape: Int
    let width: CGFloat
    let from: CGPoint
    let to: CGPoint
    let radius: CGFloat
    let stops: [(CGFloat, UInt32, CGFloat)]
}

private let iconOpen0: Set<Int> = [3, 4]

private let iconShapes0: [[CGFloat]] = [
    [924, 512, 923.9, 619.7, 923.6, 654, 923.1, 679, 922.4, 699.2, 921.5, 716.5, 920.4, 731.8, 919.1, 745.5, 917.5, 758.1, 915.8, 769.6, 913.9, 780.2, 911.7, 790.2, 909.4, 799.5, 906.8, 808.2, 904, 816.5, 901, 824.2, 897.7, 831.6, 894.2, 838.5, 890.5, 845.1, 886.6, 851.3, 882.3, 857.2, 877.9, 862.8, 873.1, 868.1, 868.1, 873.1, 862.8, 877.9, 857.2, 882.3, 851.3, 886.6, 845.1, 890.5, 838.5, 894.2, 831.6, 897.7, 824.2, 901, 816.5, 904, 808.2, 906.8, 799.5, 909.4, 790.2, 911.7, 780.2, 913.9, 769.6, 915.8, 758.1, 917.5, 745.5, 919.1, 731.8, 920.4, 716.5, 921.5, 699.2, 922.4, 679, 923.1, 654, 923.6, 619.7, 923.9, 512, 924, 404.3, 923.9, 370, 923.6, 345, 923.1, 324.8, 922.4, 307.5, 921.5, 292.2, 920.4, 278.5, 919.1, 265.9, 917.5, 254.4, 915.8, 243.8, 913.9, 233.8, 911.7, 224.5, 909.4, 215.8, 906.8, 207.5, 904, 199.8, 901, 192.4, 897.7, 185.5, 894.2, 178.9, 890.5, 172.7, 886.6, 166.8, 882.3, 161.2, 877.9, 155.9, 873.1, 150.9, 868.1, 146.1, 862.8, 141.7, 857.2, 137.4, 851.3, 133.5, 845.1, 129.8, 838.5, 126.3, 831.6, 123, 824.2, 120, 816.5, 117.2, 808.2, 114.6, 799.5, 112.3, 790.2, 110.1, 780.2, 108.2, 769.6, 106.5, 758.1, 104.9, 745.5, 103.6, 731.8, 102.5, 716.5, 101.6, 699.2, 100.9, 679, 100.4, 654, 100.1, 619.7, 100, 512, 100.1, 404.3, 100.4, 370, 100.9, 345, 101.6, 324.8, 102.5, 307.5, 103.6, 292.2, 104.9, 278.5, 106.5, 265.9, 108.2, 254.4, 110.1, 243.8, 112.3, 233.8, 114.6, 224.5, 117.2, 215.8, 120, 207.5, 123, 199.8, 126.3, 192.4, 129.8, 185.5, 133.5, 178.9, 137.4, 172.7, 141.7, 166.8, 146.1, 161.2, 150.9, 155.9, 155.9, 150.9, 161.2, 146.1, 166.8, 141.7, 172.7, 137.4, 178.9, 133.5, 185.5, 129.8, 192.4, 126.3, 199.8, 123, 207.5, 120, 215.8, 117.2, 224.5, 114.6, 233.8, 112.3, 243.8, 110.1, 254.4, 108.2, 265.9, 106.5, 278.5, 104.9, 292.2, 103.6, 307.5, 102.5, 324.8, 101.6, 345, 100.9, 370, 100.4, 404.3, 100.1, 512, 100, 619.7, 100.1, 654, 100.4, 679, 100.9, 699.2, 101.6, 716.5, 102.5, 731.8, 103.6, 745.5, 104.9, 758.1, 106.5, 769.6, 108.2, 780.2, 110.1, 790.2, 112.3, 799.5, 114.6, 808.2, 117.2, 816.5, 120, 824.2, 123, 831.6, 126.3, 838.5, 129.8, 845.1, 133.5, 851.3, 137.4, 857.2, 141.7, 862.8, 146.1, 868.1, 150.9, 873.1, 155.9, 877.9, 161.2, 882.3, 166.8, 886.6, 172.7, 890.5, 178.9, 894.2, 185.5, 897.7, 192.4, 901, 199.8, 904, 207.5, 906.8, 215.8, 909.4, 224.5, 911.7, 233.8, 913.9, 243.8, 915.8, 254.4, 917.5, 265.9, 919.1, 278.5, 920.4, 292.2, 921.5, 307.5, 922.4, 324.8, 923.1, 345, 923.6, 370, 923.9, 404.3],
    [328.7, 252, 328.6, 250.6, 328.7, 249.6, 329, 248.8, 329.4, 248.4, 330, 248.2, 330.7, 248.4, 331.7, 248.9, 332.8, 249.6, 746.7, 562, 747.7, 562.8, 748.4, 563.5, 748.8, 563.9, 748.9, 564.2, 748.6, 564.4, 748, 564.3, 747.1, 564.1, 745.8, 563.7, 549.1, 499.6, 547.8, 499.2, 546.8, 499.1, 546.1, 499.2, 545.6, 499.5, 545.4, 500, 545.4, 500.7, 545.8, 501.7, 546.4, 502.9, 679.8, 733.9, 680.4, 735.2, 680.8, 736.4, 680.9, 737.5, 680.8, 738.6, 680.3, 739.5, 679.7, 740.5, 678.8, 741.3, 677.6, 742.1, 582.8, 796.8, 581.5, 797.4, 580.3, 797.8, 579.2, 797.9, 578.1, 797.8, 577.2, 797.3, 576.2, 796.7, 575.4, 795.8, 574.6, 794.6, 441.3, 563.6, 440.6, 562.5, 439.9, 561.7, 439.3, 561.3, 438.7, 561.2, 438.2, 561.4, 437.8, 562, 437.4, 563, 437.1, 564.3, 394.2, 766.7, 393.9, 768, 393.7, 768.9, 393.4, 769.5, 393.1, 769.6, 392.9, 769.4, 392.7, 768.9, 392.5, 767.9, 392.3, 766.6],
    [331, 251.2, 330.4, 250, 330, 249.1, 329.8, 248.5, 329.9, 248.2, 330.3, 248.1, 330.9, 248.4, 331.7, 248.8, 332.8, 249.6, 746.7, 562, 747.7, 562.8, 748.4, 563.5, 748.8, 563.9, 748.9, 564.2, 748.6, 564.4, 748, 564.3, 747.1, 564.1, 745.8, 563.7, 549.1, 499.6, 547.8, 499.2, 546.8, 499.1, 546.1, 499.2, 545.6, 499.5, 545.4, 500, 545.4, 500.7, 545.8, 501.7, 546.4, 502.9, 679.8, 733.9, 680.4, 735.2, 680.8, 736.4, 680.9, 737.5, 680.8, 738.6, 680.3, 739.5, 679.7, 740.5, 678.8, 741.3, 677.6, 742.1, 635.4, 766.5, 634.1, 767.1, 632.9, 767.5, 631.8, 767.6, 630.7, 767.5, 629.8, 767, 628.8, 766.4, 628, 765.5, 627.2, 764.3],
    [394.5, 766.9, 334.2, 256.8, 745.9, 564.1],
    [332.1, 253.2, 616.4, 745.6],
]

private let iconLayers0: [IconLayer] = [
    IconLayer(shape: 0, width: 0, from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924), radius: 0, stops: [(0, 0x170D0F, 1), (1, 0x0D090B, 1)]),
    IconLayer(shape: 0, width: 0, from: CGPoint(x: 512, y: 512), to: CGPoint(x: 512, y: 512), radius: 430, stops: [(0, 0xFF2A12, 0.32), (0.4, 0xE8220F, 0.23), (0.7, 0xC8170A, 0.11), (1, 0xB81208, 0)]),
    IconLayer(shape: 0, width: 7, from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924), radius: 0, stops: [(0, 0xFF4524, 0.5), (0.5, 0x9A1A0C, 0.34), (1, 0x7A1208, 0.14)]),
    IconLayer(shape: 1, width: 32, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.012), (1, 0xFF2A12, 0.012)]),
    IconLayer(shape: 1, width: 28.3, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.012816326530612245), (1, 0xFF2A12, 0.012816326530612245)]),
    IconLayer(shape: 1, width: 24.6, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.015265306122448979), (1, 0xFF2A12, 0.015265306122448979)]),
    IconLayer(shape: 1, width: 20.9, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.019346938775510206), (1, 0xFF2A12, 0.019346938775510206)]),
    IconLayer(shape: 1, width: 17.1, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.02506122448979592), (1, 0xFF2A12, 0.02506122448979592)]),
    IconLayer(shape: 1, width: 13.4, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.03240816326530613), (1, 0xFF2A12, 0.03240816326530613)]),
    IconLayer(shape: 1, width: 9.7, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.04138775510204082), (1, 0xFF2A12, 0.04138775510204082)]),
    IconLayer(shape: 1, width: 0, from: CGPoint(x: 328, y: 246), to: CGPoint(x: 528, y: 646), radius: 0, stops: [(0, 0xFF7854, 1), (0.3, 0xFF3A1C, 1), (0.65, 0xF82A15, 1), (1, 0xE62010, 1)]),
    IconLayer(shape: 2, width: 0, from: CGPoint(x: 328, y: 246), to: CGPoint(x: 578, y: 626), radius: 0, stops: [(0, 0xFF3D1F, 1), (1, 0xF02916, 1)]),
    IconLayer(shape: 1, width: 0, from: CGPoint(x: 328, y: 246), to: CGPoint(x: 328, y: 246), radius: 110, stops: [(0, 0xFFC09C, 0.75), (0.35, 0xFF9C72, 0.4), (1, 0xFF7854, 0)]),
]

private let iconOpen1: Set<Int> = [3, 4]

private let iconShapes1: [[CGFloat]] = [
    [924, 512, 923.9, 619.7, 923.6, 654, 923.1, 679, 922.4, 699.2, 921.5, 716.5, 920.4, 731.8, 919.1, 745.5, 917.5, 758.1, 915.8, 769.6, 913.9, 780.2, 911.7, 790.2, 909.4, 799.5, 906.8, 808.2, 904, 816.5, 901, 824.2, 897.7, 831.6, 894.2, 838.5, 890.5, 845.1, 886.6, 851.3, 882.3, 857.2, 877.9, 862.8, 873.1, 868.1, 868.1, 873.1, 862.8, 877.9, 857.2, 882.3, 851.3, 886.6, 845.1, 890.5, 838.5, 894.2, 831.6, 897.7, 824.2, 901, 816.5, 904, 808.2, 906.8, 799.5, 909.4, 790.2, 911.7, 780.2, 913.9, 769.6, 915.8, 758.1, 917.5, 745.5, 919.1, 731.8, 920.4, 716.5, 921.5, 699.2, 922.4, 679, 923.1, 654, 923.6, 619.7, 923.9, 512, 924, 404.3, 923.9, 370, 923.6, 345, 923.1, 324.8, 922.4, 307.5, 921.5, 292.2, 920.4, 278.5, 919.1, 265.9, 917.5, 254.4, 915.8, 243.8, 913.9, 233.8, 911.7, 224.5, 909.4, 215.8, 906.8, 207.5, 904, 199.8, 901, 192.4, 897.7, 185.5, 894.2, 178.9, 890.5, 172.7, 886.6, 166.8, 882.3, 161.2, 877.9, 155.9, 873.1, 150.9, 868.1, 146.1, 862.8, 141.7, 857.2, 137.4, 851.3, 133.5, 845.1, 129.8, 838.5, 126.3, 831.6, 123, 824.2, 120, 816.5, 117.2, 808.2, 114.6, 799.5, 112.3, 790.2, 110.1, 780.2, 108.2, 769.6, 106.5, 758.1, 104.9, 745.5, 103.6, 731.8, 102.5, 716.5, 101.6, 699.2, 100.9, 679, 100.4, 654, 100.1, 619.7, 100, 512, 100.1, 404.3, 100.4, 370, 100.9, 345, 101.6, 324.8, 102.5, 307.5, 103.6, 292.2, 104.9, 278.5, 106.5, 265.9, 108.2, 254.4, 110.1, 243.8, 112.3, 233.8, 114.6, 224.5, 117.2, 215.8, 120, 207.5, 123, 199.8, 126.3, 192.4, 129.8, 185.5, 133.5, 178.9, 137.4, 172.7, 141.7, 166.8, 146.1, 161.2, 150.9, 155.9, 155.9, 150.9, 161.2, 146.1, 166.8, 141.7, 172.7, 137.4, 178.9, 133.5, 185.5, 129.8, 192.4, 126.3, 199.8, 123, 207.5, 120, 215.8, 117.2, 224.5, 114.6, 233.8, 112.3, 243.8, 110.1, 254.4, 108.2, 265.9, 106.5, 278.5, 104.9, 292.2, 103.6, 307.5, 102.5, 324.8, 101.6, 345, 100.9, 370, 100.4, 404.3, 100.1, 512, 100, 619.7, 100.1, 654, 100.4, 679, 100.9, 699.2, 101.6, 716.5, 102.5, 731.8, 103.6, 745.5, 104.9, 758.1, 106.5, 769.6, 108.2, 780.2, 110.1, 790.2, 112.3, 799.5, 114.6, 808.2, 117.2, 816.5, 120, 824.2, 123, 831.6, 126.3, 838.5, 129.8, 845.1, 133.5, 851.3, 137.4, 857.2, 141.7, 862.8, 146.1, 868.1, 150.9, 873.1, 155.9, 877.9, 161.2, 882.3, 166.8, 886.6, 172.7, 890.5, 178.9, 894.2, 185.5, 897.7, 192.4, 901, 199.8, 904, 207.5, 906.8, 215.8, 909.4, 224.5, 911.7, 233.8, 913.9, 243.8, 915.8, 254.4, 917.5, 265.9, 919.1, 278.5, 920.4, 292.2, 921.5, 307.5, 922.4, 324.8, 923.1, 345, 923.6, 370, 923.9, 404.3],
    [366.7, 314, 366.6, 312.6, 366.7, 311.6, 367, 310.8, 367.4, 310.4, 368, 310.2, 368.7, 310.4, 369.7, 310.9, 370.8, 311.6, 680.4, 545.2, 681.4, 546, 682.1, 546.8, 682.5, 547.4, 682.5, 548, 682.2, 548.4, 681.5, 548.8, 680.5, 549, 679.2, 549.1, 567.6, 555, 566.2, 555.1, 565.2, 555.4, 564.4, 555.9, 563.8, 556.5, 563.6, 557.3, 563.7, 558.2, 564, 559.3, 564.6, 560.5, 630.4, 674.4, 631, 675.7, 631.4, 676.9, 631.5, 678, 631.4, 679.1, 630.9, 680, 630.3, 681, 629.4, 681.8, 628.2, 682.6, 559.3, 722.4, 558, 723, 556.8, 723.4, 555.7, 723.5, 554.6, 723.4, 553.7, 722.9, 552.7, 722.3, 551.9, 721.4, 551.1, 720.2, 485.4, 606.3, 484.6, 605.2, 483.9, 604.3, 483.1, 603.8, 482.3, 603.7, 481.5, 603.8, 480.7, 604.3, 479.9, 605, 479.1, 606.1, 418.3, 699.8, 417.5, 700.9, 416.8, 701.6, 416.2, 702, 415.6, 702.1, 415.2, 701.8, 414.8, 701.1, 414.5, 700.2, 414.3, 698.8],
    [369, 313.2, 368.4, 312, 368, 311.1, 367.8, 310.5, 367.9, 310.2, 368.3, 310.1, 368.9, 310.4, 369.7, 310.8, 370.8, 311.6, 680.4, 545.2, 681.4, 546, 682.1, 546.8, 682.5, 547.4, 682.5, 548, 682.2, 548.4, 681.5, 548.8, 680.5, 549, 679.2, 549.1, 567.6, 555, 566.2, 555.1, 565.2, 555.4, 564.4, 555.9, 563.8, 556.5, 563.6, 557.3, 563.7, 558.2, 564, 559.3, 564.6, 560.5, 630.4, 674.4, 631, 675.7, 631.4, 676.9, 631.5, 678, 631.4, 679.1, 630.9, 680, 630.3, 681, 629.4, 681.8, 628.2, 682.6, 599, 699.5, 597.7, 700.1, 596.5, 700.5, 595.4, 700.6, 594.3, 700.5, 593.4, 700, 592.4, 699.4, 591.6, 698.5, 590.8, 697.3],
    [416.1, 700.6, 370.7, 316.1, 680.9, 547.7],
    [369.1, 313.4, 583.4, 684.5],
    [204, 286, 205.3, 266.8, 209.1, 250.1, 215.5, 236, 224.5, 224.5, 236, 215.5, 250.1, 209.1, 266.8, 205.3, 286, 204, 366, 204, 367.4, 204.1, 368.6, 204.4, 369.7, 204.8, 370.5, 205.5, 371.2, 206.3, 371.6, 207.4, 371.9, 208.6, 372, 210, 372, 254, 371.9, 255.4, 371.6, 256.6, 371.2, 257.7, 370.5, 258.5, 369.7, 259.2, 368.6, 259.6, 367.4, 259.9, 366, 260, 286, 260, 279.9, 260.4, 274.6, 261.6, 270.2, 263.7, 266.5, 266.5, 263.7, 270.2, 261.6, 274.6, 260.4, 279.9, 260, 286, 260, 366, 259.9, 367.4, 259.6, 368.6, 259.2, 369.7, 258.5, 370.5, 257.7, 371.2, 256.6, 371.6, 255.4, 371.9, 254, 372, 210, 372, 208.6, 371.9, 207.4, 371.6, 206.3, 371.2, 205.5, 370.5, 204.8, 369.7, 204.4, 368.6, 204.1, 367.4, 204, 366],
    [820, 286, 818.7, 266.8, 814.9, 250.1, 808.5, 236, 799.5, 224.5, 788, 215.5, 773.9, 209.1, 757.2, 205.3, 738, 204, 658, 204, 656.6, 204.1, 655.4, 204.4, 654.3, 204.8, 653.5, 205.5, 652.8, 206.3, 652.4, 207.4, 652.1, 208.6, 652, 210, 652, 254, 652.1, 255.4, 652.4, 256.6, 652.8, 257.7, 653.5, 258.5, 654.3, 259.2, 655.4, 259.6, 656.6, 259.9, 658, 260, 738, 260, 744.1, 260.4, 749.4, 261.6, 753.8, 263.7, 757.5, 266.5, 760.3, 270.2, 762.4, 274.6, 763.6, 279.9, 764, 286, 764, 366, 764.1, 367.4, 764.4, 368.6, 764.8, 369.7, 765.5, 370.5, 766.3, 371.2, 767.4, 371.6, 768.6, 371.9, 770, 372, 814, 372, 815.4, 371.9, 816.6, 371.6, 817.7, 371.2, 818.5, 370.5, 819.2, 369.7, 819.6, 368.6, 819.9, 367.4, 820, 366],
    [204, 738, 205.3, 757.2, 209.1, 773.9, 215.5, 788, 224.5, 799.5, 236, 808.5, 250.1, 814.9, 266.8, 818.7, 286, 820, 366, 820, 367.4, 819.9, 368.6, 819.6, 369.7, 819.2, 370.5, 818.5, 371.2, 817.7, 371.6, 816.6, 371.9, 815.4, 372, 814, 372, 770, 371.9, 768.6, 371.6, 767.4, 371.2, 766.3, 370.5, 765.5, 369.7, 764.8, 368.6, 764.4, 367.4, 764.1, 366, 764, 286, 764, 279.9, 763.6, 274.6, 762.4, 270.2, 760.3, 266.5, 757.5, 263.7, 753.8, 261.6, 749.4, 260.4, 744.1, 260, 738, 260, 658, 259.9, 656.6, 259.6, 655.4, 259.2, 654.3, 258.5, 653.5, 257.7, 652.8, 256.6, 652.4, 255.4, 652.1, 254, 652, 210, 652, 208.6, 652.1, 207.4, 652.4, 206.3, 652.8, 205.5, 653.5, 204.8, 654.3, 204.4, 655.4, 204.1, 656.6, 204, 658],
    [820, 738, 818.7, 757.2, 814.9, 773.9, 808.5, 788, 799.5, 799.5, 788, 808.5, 773.9, 814.9, 757.2, 818.7, 738, 820, 658, 820, 656.6, 819.9, 655.4, 819.6, 654.3, 819.2, 653.5, 818.5, 652.8, 817.7, 652.4, 816.6, 652.1, 815.4, 652, 814, 652, 770, 652.1, 768.6, 652.4, 767.4, 652.8, 766.3, 653.5, 765.5, 654.3, 764.8, 655.4, 764.4, 656.6, 764.1, 658, 764, 738, 764, 744.1, 763.6, 749.4, 762.4, 753.8, 760.3, 757.5, 757.5, 760.3, 753.8, 762.4, 749.4, 763.6, 744.1, 764, 738, 764, 658, 764.1, 656.6, 764.4, 655.4, 764.8, 654.3, 765.5, 653.5, 766.3, 652.8, 767.4, 652.4, 768.6, 652.1, 770, 652, 814, 652, 815.4, 652.1, 816.6, 652.4, 817.7, 652.8, 818.5, 653.5, 819.2, 654.3, 819.6, 655.4, 819.9, 656.6, 820, 658],
]

private let iconLayers1: [IconLayer] = [
    IconLayer(shape: 0, width: 0, from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924), radius: 0, stops: [(0, 0x170D0F, 1), (1, 0x0D090B, 1)]),
    IconLayer(shape: 0, width: 0, from: CGPoint(x: 512, y: 512), to: CGPoint(x: 512, y: 512), radius: 430, stops: [(0, 0xFF2A12, 0.32), (0.4, 0xE8220F, 0.23), (0.7, 0xC8170A, 0.11), (1, 0xB81208, 0)]),
    IconLayer(shape: 0, width: 7, from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924), radius: 0, stops: [(0, 0xFF4524, 0.5), (0.5, 0x9A1A0C, 0.34), (1, 0x7A1208, 0.14)]),
    IconLayer(shape: 5, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 6, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 7, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 8, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 1, width: 68, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.022), (1, 0xFF2A12, 0.022)]),
    IconLayer(shape: 1, width: 59.1, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.023428571428571427), (1, 0xFF2A12, 0.023428571428571427)]),
    IconLayer(shape: 1, width: 50.3, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.027714285714285712), (1, 0xFF2A12, 0.027714285714285712)]),
    IconLayer(shape: 1, width: 41.4, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.03485714285714286), (1, 0xFF2A12, 0.03485714285714286)]),
    IconLayer(shape: 1, width: 32.6, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.04485714285714286), (1, 0xFF2A12, 0.04485714285714286)]),
    IconLayer(shape: 1, width: 23.7, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.05771428571428572), (1, 0xFF2A12, 0.05771428571428572)]),
    IconLayer(shape: 1, width: 14.9, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.07342857142857143), (1, 0xFF2A12, 0.07342857142857143)]),
    IconLayer(shape: 1, width: 0, from: CGPoint(x: 366, y: 308), to: CGPoint(x: 566, y: 708), radius: 0, stops: [(0, 0xFF7854, 1), (0.3, 0xFF3A1C, 1), (0.65, 0xF82A15, 1), (1, 0xE62010, 1)]),
    IconLayer(shape: 2, width: 0, from: CGPoint(x: 366, y: 308), to: CGPoint(x: 616, y: 688), radius: 0, stops: [(0, 0xFF3A1E, 1), (0.5, 0xF62C16, 1), (1, 0xE42412, 1)]),
    IconLayer(shape: 1, width: 0, from: CGPoint(x: 366, y: 308), to: CGPoint(x: 366, y: 308), radius: 110, stops: [(0, 0xFFC09C, 0.75), (0.35, 0xFF9C72, 0.4), (1, 0xFF7854, 0)]),
]

private let iconOpen2: Set<Int> = [3, 4, 6, 8, 10, 12]

private let iconShapes2: [[CGFloat]] = [
    [924, 512, 923.9, 619.7, 923.6, 654, 923.1, 679, 922.4, 699.2, 921.5, 716.5, 920.4, 731.8, 919.1, 745.5, 917.5, 758.1, 915.8, 769.6, 913.9, 780.2, 911.7, 790.2, 909.4, 799.5, 906.8, 808.2, 904, 816.5, 901, 824.2, 897.7, 831.6, 894.2, 838.5, 890.5, 845.1, 886.6, 851.3, 882.3, 857.2, 877.9, 862.8, 873.1, 868.1, 868.1, 873.1, 862.8, 877.9, 857.2, 882.3, 851.3, 886.6, 845.1, 890.5, 838.5, 894.2, 831.6, 897.7, 824.2, 901, 816.5, 904, 808.2, 906.8, 799.5, 909.4, 790.2, 911.7, 780.2, 913.9, 769.6, 915.8, 758.1, 917.5, 745.5, 919.1, 731.8, 920.4, 716.5, 921.5, 699.2, 922.4, 679, 923.1, 654, 923.6, 619.7, 923.9, 512, 924, 404.3, 923.9, 370, 923.6, 345, 923.1, 324.8, 922.4, 307.5, 921.5, 292.2, 920.4, 278.5, 919.1, 265.9, 917.5, 254.4, 915.8, 243.8, 913.9, 233.8, 911.7, 224.5, 909.4, 215.8, 906.8, 207.5, 904, 199.8, 901, 192.4, 897.7, 185.5, 894.2, 178.9, 890.5, 172.7, 886.6, 166.8, 882.3, 161.2, 877.9, 155.9, 873.1, 150.9, 868.1, 146.1, 862.8, 141.7, 857.2, 137.4, 851.3, 133.5, 845.1, 129.8, 838.5, 126.3, 831.6, 123, 824.2, 120, 816.5, 117.2, 808.2, 114.6, 799.5, 112.3, 790.2, 110.1, 780.2, 108.2, 769.6, 106.5, 758.1, 104.9, 745.5, 103.6, 731.8, 102.5, 716.5, 101.6, 699.2, 100.9, 679, 100.4, 654, 100.1, 619.7, 100, 512, 100.1, 404.3, 100.4, 370, 100.9, 345, 101.6, 324.8, 102.5, 307.5, 103.6, 292.2, 104.9, 278.5, 106.5, 265.9, 108.2, 254.4, 110.1, 243.8, 112.3, 233.8, 114.6, 224.5, 117.2, 215.8, 120, 207.5, 123, 199.8, 126.3, 192.4, 129.8, 185.5, 133.5, 178.9, 137.4, 172.7, 141.7, 166.8, 146.1, 161.2, 150.9, 155.9, 155.9, 150.9, 161.2, 146.1, 166.8, 141.7, 172.7, 137.4, 178.9, 133.5, 185.5, 129.8, 192.4, 126.3, 199.8, 123, 207.5, 120, 215.8, 117.2, 224.5, 114.6, 233.8, 112.3, 243.8, 110.1, 254.4, 108.2, 265.9, 106.5, 278.5, 104.9, 292.2, 103.6, 307.5, 102.5, 324.8, 101.6, 345, 100.9, 370, 100.4, 404.3, 100.1, 512, 100, 619.7, 100.1, 654, 100.4, 679, 100.9, 699.2, 101.6, 716.5, 102.5, 731.8, 103.6, 745.5, 104.9, 758.1, 106.5, 769.6, 108.2, 780.2, 110.1, 790.2, 112.3, 799.5, 114.6, 808.2, 117.2, 816.5, 120, 824.2, 123, 831.6, 126.3, 838.5, 129.8, 845.1, 133.5, 851.3, 137.4, 857.2, 141.7, 862.8, 146.1, 868.1, 150.9, 873.1, 155.9, 877.9, 161.2, 882.3, 166.8, 886.6, 172.7, 890.5, 178.9, 894.2, 185.5, 897.7, 192.4, 901, 199.8, 904, 207.5, 906.8, 215.8, 909.4, 224.5, 911.7, 233.8, 913.9, 243.8, 915.8, 254.4, 917.5, 265.9, 919.1, 278.5, 920.4, 292.2, 921.5, 307.5, 922.4, 324.8, 923.1, 345, 923.6, 370, 923.9, 404.3],
    [374.7, 321, 374.6, 319.6, 374.7, 318.6, 375, 317.8, 375.4, 317.4, 376, 317.2, 376.7, 317.4, 377.7, 317.9, 378.8, 318.6, 670, 538.3, 671, 539.1, 671.7, 539.9, 672.1, 540.5, 672.1, 541.1, 671.8, 541.6, 671.1, 541.9, 670.1, 542.2, 668.8, 542.3, 560.1, 550.1, 558.7, 550.3, 557.7, 550.6, 556.9, 551.1, 556.3, 551.7, 556.1, 552.5, 556.2, 553.4, 556.5, 554.5, 557.1, 555.7, 618.7, 662.4, 619.3, 663.7, 619.7, 664.9, 619.8, 666, 619.7, 667.1, 619.2, 668, 618.6, 669, 617.7, 669.8, 616.5, 670.6, 560.7, 702.8, 559.4, 703.4, 558.2, 703.8, 557.1, 703.9, 556, 703.8, 555.1, 703.3, 554.1, 702.7, 553.3, 701.8, 552.5, 700.6, 490.9, 593.9, 490.1, 592.8, 489.4, 591.9, 488.6, 591.4, 487.8, 591.2, 487, 591.4, 486.2, 591.8, 485.4, 592.6, 484.5, 593.7, 423.6, 683.9, 422.8, 685, 422, 685.7, 421.4, 686.1, 420.9, 686.2, 420.4, 685.9, 420, 685.2, 419.7, 684.3, 419.5, 682.9],
    [377, 320.2, 376.4, 319, 376, 318.1, 375.8, 317.5, 375.9, 317.2, 376.3, 317.1, 376.9, 317.4, 377.7, 317.8, 378.8, 318.6, 670, 538.3, 671, 539.1, 671.7, 539.9, 672.1, 540.5, 672.1, 541.1, 671.8, 541.6, 671.1, 541.9, 670.1, 542.2, 668.8, 542.3, 560.1, 550.1, 558.7, 550.3, 557.7, 550.6, 556.9, 551.1, 556.3, 551.7, 556.1, 552.5, 556.2, 553.4, 556.5, 554.5, 557.1, 555.7, 618.7, 662.4, 619.3, 663.7, 619.7, 664.9, 619.8, 666, 619.7, 667.1, 619.2, 668, 618.6, 669, 617.7, 669.8, 616.5, 670.6, 593.8, 683.7, 592.5, 684.3, 591.3, 684.7, 590.2, 684.8, 589.1, 684.7, 588.2, 684.2, 587.2, 683.6, 586.4, 682.7, 585.6, 681.5],
    [421.2, 684.9, 378.4, 322.6, 670.7, 540.9],
    [376.9, 320.1, 578.8, 669.8],
    [204, 286, 205.3, 266.8, 209.1, 250.1, 215.5, 236, 224.5, 224.5, 236, 215.5, 250.1, 209.1, 266.8, 205.3, 286, 204, 358, 204, 359.4, 204.1, 360.6, 204.4, 361.7, 204.8, 362.5, 205.5, 363.2, 206.3, 363.6, 207.4, 363.9, 208.6, 364, 210, 364, 238, 363.9, 239.4, 363.6, 240.6, 363.2, 241.7, 362.5, 242.5, 361.7, 243.2, 360.6, 243.6, 359.4, 243.9, 358, 244, 286, 244, 276.2, 244.7, 267.6, 246.6, 260.4, 249.9, 254.5, 254.5, 249.9, 260.4, 246.6, 267.6, 244.7, 276.2, 244, 286, 244, 358, 243.9, 359.4, 243.6, 360.6, 243.2, 361.7, 242.5, 362.5, 241.7, 363.2, 240.6, 363.6, 239.4, 363.9, 238, 364, 210, 364, 208.6, 363.9, 207.4, 363.6, 206.3, 363.2, 205.5, 362.5, 204.8, 361.7, 204.4, 360.6, 204.1, 359.4, 204, 358],
    [350, 216, 286, 216, 269.6, 217.1, 255.4, 220.4, 243.3, 225.8, 233.5, 233.5, 225.8, 243.3, 220.4, 255.4, 217.1, 269.6, 216, 286, 216, 350],
    [820, 286, 818.7, 266.8, 814.9, 250.1, 808.5, 236, 799.5, 224.5, 788, 215.5, 773.9, 209.1, 757.2, 205.3, 738, 204, 666, 204, 664.6, 204.1, 663.4, 204.4, 662.3, 204.8, 661.5, 205.5, 660.8, 206.3, 660.4, 207.4, 660.1, 208.6, 660, 210, 660, 238, 660.1, 239.4, 660.4, 240.6, 660.8, 241.7, 661.5, 242.5, 662.3, 243.2, 663.4, 243.6, 664.6, 243.9, 666, 244, 738, 244, 747.8, 244.7, 756.4, 246.6, 763.6, 249.9, 769.5, 254.5, 774.1, 260.4, 777.4, 267.6, 779.3, 276.2, 780, 286, 780, 358, 780.1, 359.4, 780.4, 360.6, 780.8, 361.7, 781.5, 362.5, 782.3, 363.2, 783.4, 363.6, 784.6, 363.9, 786, 364, 814, 364, 815.4, 363.9, 816.6, 363.6, 817.7, 363.2, 818.5, 362.5, 819.2, 361.7, 819.6, 360.6, 819.9, 359.4, 820, 358],
    [674, 216, 738, 216, 754.4, 217.1, 768.6, 220.4, 780.7, 225.8, 790.5, 233.5, 798.2, 243.3, 803.6, 255.4, 806.9, 269.6, 808, 286, 808, 350],
    [204, 738, 205.3, 757.2, 209.1, 773.9, 215.5, 788, 224.5, 799.5, 236, 808.5, 250.1, 814.9, 266.8, 818.7, 286, 820, 358, 820, 359.4, 819.9, 360.6, 819.6, 361.7, 819.2, 362.5, 818.5, 363.2, 817.7, 363.6, 816.6, 363.9, 815.4, 364, 814, 364, 786, 363.9, 784.6, 363.6, 783.4, 363.2, 782.3, 362.5, 781.5, 361.7, 780.8, 360.6, 780.4, 359.4, 780.1, 358, 780, 286, 780, 276.2, 779.3, 267.6, 777.4, 260.4, 774.1, 254.5, 769.5, 249.9, 763.6, 246.6, 756.4, 244.7, 747.8, 244, 738, 244, 666, 243.9, 664.6, 243.6, 663.4, 243.2, 662.3, 242.5, 661.5, 241.7, 660.8, 240.6, 660.4, 239.4, 660.1, 238, 660, 210, 660, 208.6, 660.1, 207.4, 660.4, 206.3, 660.8, 205.5, 661.5, 204.8, 662.3, 204.4, 663.4, 204.1, 664.6, 204, 666],
    [350, 790.4, 286, 790.4, 269.6, 789.3, 255.4, 786, 243.3, 780.6, 233.5, 772.9, 225.8, 763.1, 220.4, 751, 217.1, 736.8, 216, 720.4, 216, 674],
    [820, 738, 818.7, 757.2, 814.9, 773.9, 808.5, 788, 799.5, 799.5, 788, 808.5, 773.9, 814.9, 757.2, 818.7, 738, 820, 666, 820, 664.6, 819.9, 663.4, 819.6, 662.3, 819.2, 661.5, 818.5, 660.8, 817.7, 660.4, 816.6, 660.1, 815.4, 660, 814, 660, 786, 660.1, 784.6, 660.4, 783.4, 660.8, 782.3, 661.5, 781.5, 662.3, 780.8, 663.4, 780.4, 664.6, 780.1, 666, 780, 738, 780, 747.8, 779.3, 756.4, 777.4, 763.6, 774.1, 769.5, 769.5, 774.1, 763.6, 777.4, 756.4, 779.3, 747.8, 780, 738, 780, 666, 780.1, 664.6, 780.4, 663.4, 780.8, 662.3, 781.5, 661.5, 782.3, 660.8, 783.4, 660.4, 784.6, 660.1, 786, 660, 814, 660, 815.4, 660.1, 816.6, 660.4, 817.7, 660.8, 818.5, 661.5, 819.2, 662.3, 819.6, 663.4, 819.9, 664.6, 820, 666],
    [674, 790.4, 738, 790.4, 754.4, 789.3, 768.6, 786, 780.7, 780.6, 790.5, 772.9, 798.2, 763.1, 803.6, 751, 806.9, 736.8, 808, 720.4, 808, 674],
]

private let iconLayers2: [IconLayer] = [
    IconLayer(shape: 0, width: 0, from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924), radius: 0, stops: [(0, 0x170D0F, 1), (1, 0x0D090B, 1)]),
    IconLayer(shape: 0, width: 0, from: CGPoint(x: 512, y: 512), to: CGPoint(x: 512, y: 512), radius: 430, stops: [(0, 0xFF2A12, 0.32), (0.4, 0xE8220F, 0.23), (0.7, 0xC8170A, 0.11), (1, 0xB81208, 0)]),
    IconLayer(shape: 0, width: 4, from: CGPoint(x: 512, y: 100), to: CGPoint(x: 512, y: 924), radius: 0, stops: [(0, 0xFF4524, 0.5), (0.5, 0x9A1A0C, 0.34), (1, 0x7A1208, 0.14)]),
    IconLayer(shape: 5, width: 52, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.018), (1, 0xFF2A12, 0.018)]),
    IconLayer(shape: 5, width: 42, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.026), (1, 0xFF2A12, 0.026)]),
    IconLayer(shape: 5, width: 32, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.034), (1, 0xFF2A12, 0.034)]),
    IconLayer(shape: 5, width: 22, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.041999999999999996), (1, 0xFF2A12, 0.041999999999999996)]),
    IconLayer(shape: 5, width: 12, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.05), (1, 0xFF2A12, 0.05)]),
    IconLayer(shape: 5, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 6, width: 16, from: CGPoint(x: 228, y: 228), to: CGPoint(x: 228, y: 228), radius: 134, stops: [(0, 0xFF8A6C, 0.13019999999999998), (0.6, 0xFF8A6C, 0.093), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 6, width: 10, from: CGPoint(x: 228, y: 228), to: CGPoint(x: 228, y: 228), radius: 134, stops: [(0, 0xFF8A6C, 0.1953), (0.6, 0xFF8A6C, 0.1395), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 6, width: 5, from: CGPoint(x: 228, y: 228), to: CGPoint(x: 228, y: 228), radius: 134, stops: [(0, 0xFF8A6C, 0.26039999999999996), (0.6, 0xFF8A6C, 0.186), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 7, width: 52, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.018), (1, 0xFF2A12, 0.018)]),
    IconLayer(shape: 7, width: 42, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.026), (1, 0xFF2A12, 0.026)]),
    IconLayer(shape: 7, width: 32, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.034), (1, 0xFF2A12, 0.034)]),
    IconLayer(shape: 7, width: 22, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.041999999999999996), (1, 0xFF2A12, 0.041999999999999996)]),
    IconLayer(shape: 7, width: 12, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.05), (1, 0xFF2A12, 0.05)]),
    IconLayer(shape: 7, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 8, width: 16, from: CGPoint(x: 796, y: 228), to: CGPoint(x: 796, y: 228), radius: 134, stops: [(0, 0xFF8A6C, 0.13019999999999998), (0.6, 0xFF8A6C, 0.093), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 8, width: 10, from: CGPoint(x: 796, y: 228), to: CGPoint(x: 796, y: 228), radius: 134, stops: [(0, 0xFF8A6C, 0.1953), (0.6, 0xFF8A6C, 0.1395), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 8, width: 5, from: CGPoint(x: 796, y: 228), to: CGPoint(x: 796, y: 228), radius: 134, stops: [(0, 0xFF8A6C, 0.26039999999999996), (0.6, 0xFF8A6C, 0.186), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 9, width: 52, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.018), (1, 0xFF2A12, 0.018)]),
    IconLayer(shape: 9, width: 42, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.026), (1, 0xFF2A12, 0.026)]),
    IconLayer(shape: 9, width: 32, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.034), (1, 0xFF2A12, 0.034)]),
    IconLayer(shape: 9, width: 22, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.041999999999999996), (1, 0xFF2A12, 0.041999999999999996)]),
    IconLayer(shape: 9, width: 12, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.05), (1, 0xFF2A12, 0.05)]),
    IconLayer(shape: 9, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 10, width: 16, from: CGPoint(x: 228, y: 796), to: CGPoint(x: 228, y: 796), radius: 134, stops: [(0, 0xFF8A6C, 0.063), (0.6, 0xFF8A6C, 0.045), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 10, width: 10, from: CGPoint(x: 228, y: 796), to: CGPoint(x: 228, y: 796), radius: 134, stops: [(0, 0xFF8A6C, 0.0945), (0.6, 0xFF8A6C, 0.0675), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 10, width: 5, from: CGPoint(x: 228, y: 796), to: CGPoint(x: 228, y: 796), radius: 134, stops: [(0, 0xFF8A6C, 0.126), (0.6, 0xFF8A6C, 0.09), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 11, width: 52, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.018), (1, 0xFF2A12, 0.018)]),
    IconLayer(shape: 11, width: 42, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.026), (1, 0xFF2A12, 0.026)]),
    IconLayer(shape: 11, width: 32, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.034), (1, 0xFF2A12, 0.034)]),
    IconLayer(shape: 11, width: 22, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.041999999999999996), (1, 0xFF2A12, 0.041999999999999996)]),
    IconLayer(shape: 11, width: 12, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.05), (1, 0xFF2A12, 0.05)]),
    IconLayer(shape: 11, width: 0, from: CGPoint(x: 204, y: 204), to: CGPoint(x: 620, y: 820), radius: 0, stops: [(0, 0xFF3A22, 1), (0.5, 0xE02418, 1), (1, 0xB5170D, 1)]),
    IconLayer(shape: 12, width: 16, from: CGPoint(x: 796, y: 796), to: CGPoint(x: 796, y: 796), radius: 134, stops: [(0, 0xFF8A6C, 0.063), (0.6, 0xFF8A6C, 0.045), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 12, width: 10, from: CGPoint(x: 796, y: 796), to: CGPoint(x: 796, y: 796), radius: 134, stops: [(0, 0xFF8A6C, 0.0945), (0.6, 0xFF8A6C, 0.0675), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 12, width: 5, from: CGPoint(x: 796, y: 796), to: CGPoint(x: 796, y: 796), radius: 134, stops: [(0, 0xFF8A6C, 0.126), (0.6, 0xFF8A6C, 0.09), (1, 0xFF8A6C, 0)]),
    IconLayer(shape: 1, width: 118, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.012), (1, 0xFF2A12, 0.012)]),
    IconLayer(shape: 1, width: 110, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.012244897959183675), (1, 0xFF2A12, 0.012244897959183675)]),
    IconLayer(shape: 1, width: 102, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.012979591836734694), (1, 0xFF2A12, 0.012979591836734694)]),
    IconLayer(shape: 1, width: 94, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.014204081632653062), (1, 0xFF2A12, 0.014204081632653062)]),
    IconLayer(shape: 1, width: 86, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.015918367346938776), (1, 0xFF2A12, 0.015918367346938776)]),
    IconLayer(shape: 1, width: 78, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.018122448979591838), (1, 0xFF2A12, 0.018122448979591838)]),
    IconLayer(shape: 1, width: 70, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.020816326530612245), (1, 0xFF2A12, 0.020816326530612245)]),
    IconLayer(shape: 1, width: 62, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.024), (1, 0xFF2A12, 0.024)]),
    IconLayer(shape: 1, width: 54, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.0276734693877551), (1, 0xFF2A12, 0.0276734693877551)]),
    IconLayer(shape: 1, width: 46, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.03183673469387756), (1, 0xFF2A12, 0.03183673469387756)]),
    IconLayer(shape: 1, width: 38, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.036489795918367346), (1, 0xFF2A12, 0.036489795918367346)]),
    IconLayer(shape: 1, width: 30, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.04163265306122449), (1, 0xFF2A12, 0.04163265306122449)]),
    IconLayer(shape: 1, width: 22, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.047265306122448975), (1, 0xFF2A12, 0.047265306122448975)]),
    IconLayer(shape: 1, width: 14, from: CGPoint(x: 0, y: 0), to: CGPoint(x: 0, y: 1024), radius: 0, stops: [(0, 0xFF2A12, 0.053387755102040815), (1, 0xFF2A12, 0.053387755102040815)]),
    IconLayer(shape: 1, width: 0, from: CGPoint(x: 374, y: 315), to: CGPoint(x: 574, y: 715), radius: 0, stops: [(0, 0xFF7854, 1), (0.3, 0xFF3A1C, 1), (0.65, 0xF82A15, 1), (1, 0xC8180E, 1)]),
    IconLayer(shape: 2, width: 0, from: CGPoint(x: 374, y: 315), to: CGPoint(x: 624, y: 695), radius: 0, stops: [(0, 0xFF3A1E, 1), (0.45, 0xD82110, 1), (1, 0x9E1109, 1)]),
    IconLayer(shape: 3, width: 6, from: CGPoint(x: 374, y: 315), to: CGPoint(x: 634, y: 645), radius: 0, stops: [(0, 0xFFA578, 1), (0.5, 0xFF7048, 0.7), (1, 0xFF3B1A, 0)]),
    IconLayer(shape: 4, width: 4, from: CGPoint(x: 374, y: 315), to: CGPoint(x: 589, y: 687), radius: 0, stops: [(0, 0xFFB090, 0.9), (0.5, 0xFF8464, 0.5), (1, 0xFF5438, 0)]),
    IconLayer(shape: 3, width: 3, from: CGPoint(x: 374, y: 315), to: CGPoint(x: 674, y: 535), radius: 0, stops: [(0, 0xFF7056, 0.6), (1, 0xFF7056, 0.4)]),
    IconLayer(shape: 1, width: 0, from: CGPoint(x: 374, y: 315), to: CGPoint(x: 374, y: 315), radius: 110, stops: [(0, 0xFFC09C, 0.75), (0.35, 0xFF9C72, 0.4), (1, 0xFF7854, 0)]),
]

/// Draws the icon into the current graphics context, covering 0..<pixels.
private func drawIcon(pixels: CGFloat) {
    guard let context = NSGraphicsContext.current?.cgContext else { return }
    let shapes = pixels <= 16 ? iconShapes0 : (pixels <= 64 ? iconShapes1 : iconShapes2)
    let layers = pixels <= 16 ? iconLayers0 : (pixels <= 64 ? iconLayers1 : iconLayers2)
    let open = pixels <= 16 ? iconOpen0 : (pixels <= 64 ? iconOpen1 : iconOpen2)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!

    context.saveGState()
    context.translateBy(x: 0, y: pixels)
    context.scaleBy(x: pixels / 1024, y: -pixels / 1024)
    context.setLineJoin(.round)
    context.setLineCap(.round)

    for layer in layers {
        let points = shapes[layer.shape]
        let path = CGMutablePath()
        path.addLines(between: stride(from: 0, to: points.count, by: 2).map { CGPoint(x: points[$0], y: points[$0 + 1]) })
        if !open.contains(layer.shape) { path.closeSubpath() }

        let colors = layer.stops.map { stop in
            CGColor(
                colorSpace: space,
                components: [
                    CGFloat((stop.1 >> 16) & 0xFF) / 255,
                    CGFloat((stop.1 >> 8) & 0xFF) / 255,
                    CGFloat(stop.1 & 0xFF) / 255,
                    stop.2,
                ]
            )!
        }
        let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: layer.stops.map(\.0))!

        context.saveGState()
        context.addPath(path)
        if layer.width > 0 {
            context.setLineWidth(layer.width)
            context.replacePathWithStrokedPath()
        }
        context.clip()
        if layer.radius > 0 {
            context.drawRadialGradient(gradient, startCenter: layer.from, startRadius: 0, endCenter: layer.from, endRadius: layer.radius, options: [.drawsAfterEndLocation])
        } else {
            context.drawLinearGradient(gradient, start: layer.from, end: layer.to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        context.restoreGState()
    }
    context.restoreGState()
}
// ICON-END

@MainActor
final class GradientBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let gradient = NSGradient(colors: [
            NSColor(srgbRed: 15 / 255, green: 14 / 255, blue: 17 / 255, alpha: 1),
            NSColor(srgbRed: 7 / 255, green: 5 / 255, blue: 7 / 255, alpha: 1),
            NSColor(srgbRed: 28 / 255, green: 7 / 255, blue: 10 / 255, alpha: 1),
        ])!
        gradient.draw(in: bounds, angle: 15)
    }
}

@MainActor
final class AppGlyphView: NSImageView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        image = Branding.makeAppIconImage(size: PermissionOnboardingLayout.headerIconSize)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
final class StatusChipView: NSView {
    init(text: String, foreground: NSColor, background: NSColor) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.backgroundColor = background.cgColor

        let label = NSTextField(labelWithString: text)
        label.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
        label.textColor = foreground
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        let check = NSImageView()
        check.translatesAutoresizingMaskIntoConstraints = false
        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: text)
        check.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        check.contentTintColor = foreground
        addSubview(check)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            check.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 8),
            check.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            check.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }
}

@MainActor
final class PrimaryActionButton: NSButton {
    override var isHighlighted: Bool {
        didSet {
            updateAppearance()
        }
    }

    init(title: String, target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        self.title = title
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        isBordered = false
        focusRingType = .none
        setButtonType(.momentaryPushIn)
        updateAttributedTitle()
        updateAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
    }

    private func updateAttributedTitle() {
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .font: NSFont.systemFont(ofSize: 16, weight: .semibold),
                .foregroundColor: NSColor.white,
                .paragraphStyle: paragraphStyle,
            ]
        )
    }

    private func updateAppearance() {
        layer?.backgroundColor = (
            isHighlighted
            ? NSColor(srgbRed: 0.66, green: 0.07, blue: 0.05, alpha: 1)
            : NSColor(srgbRed: 0.80, green: 0.10, blue: 0.07, alpha: 1)
        ).cgColor
        alphaValue = isEnabled ? 1 : 0.45
    }
}

@MainActor
final class AccessoryBackButton: NSButton {
    override var isHighlighted: Bool {
        didSet {
            alphaValue = isHighlighted ? 0.66 : 1
        }
    }

    init(target: AnyObject?, action: Selector) {
        super.init(frame: .zero)
        self.target = target
        self.action = action
        translatesAutoresizingMaskIntoConstraints = false
        isBordered = false
        focusRingType = .none
        image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
        contentTintColor = NSColor.labelColor.withAlphaComponent(0.72)
        if let cell = cell as? NSButtonCell {
            cell.imagePosition = .imageOnly
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}
