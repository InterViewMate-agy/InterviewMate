import Carbon.HIToolbox
import Foundation
import os

/// Global hotkey service backed by Carbon HIToolbox (`InstallEventHandler` + `RegisterEventHotKey`),
/// which works system-wide without requiring macOS Accessibility permission.
/// Supports all 19 shortcuts with graceful per-hotkey conflict isolation and safe weak-token
/// trampoline dispatch (zero UAF risk during teardown or off-main-thread deallocation).
@MainActor
public final class CarbonHotKeyService: GlobalHotKeyServiceProtocol {
    public struct HotKeyBinding: Sendable, Equatable {
        public let action: GlobalHotKeyAction
        public let keyCode: UInt32
        public let modifiers: UInt32

        public init(action: GlobalHotKeyAction, keyCode: UInt32, modifiers: UInt32) {
            self.action = action
            self.keyCode = keyCode
            self.modifiers = modifiers
        }
    }

    internal typealias RegisterHotKeyClosure = (
        _ keyCode: UInt32,
        _ modifiers: UInt32,
        _ hotKeyID: EventHotKeyID,
        _ target: EventTargetRef?,
        _ outRef: UnsafeMutablePointer<EventHotKeyRef?>
    ) -> OSStatus

    /// Four-char Carbon signature `'IMHK'`.
    public nonisolated static let hotKeySignature: OSType = 0x494D_484B

    public nonisolated static let defaultModifiers: UInt32 = UInt32(optionKey | shiftKey)

    public nonisolated static let defaultBindings: [HotKeyBinding] = [
        HotKeyBinding(action: .toggleHUD, keyCode: UInt32(kVK_ANSI_H), modifiers: defaultModifiers),
        HotKeyBinding(action: .answerNow, keyCode: UInt32(kVK_ANSI_A), modifiers: defaultModifiers),
        HotKeyBinding(action: .captureScreen, keyCode: UInt32(kVK_ANSI_S), modifiers: defaultModifiers),
        HotKeyBinding(action: .toggleListening, keyCode: UInt32(kVK_ANSI_L), modifiers: defaultModifiers),
        HotKeyBinding(action: .toggleClickThrough, keyCode: UInt32(kVK_ANSI_T), modifiers: defaultModifiers),
        HotKeyBinding(action: .clearAnswer, keyCode: UInt32(kVK_ANSI_C), modifiers: defaultModifiers),
        HotKeyBinding(action: .moveLeft, keyCode: UInt32(kVK_LeftArrow), modifiers: defaultModifiers),
        HotKeyBinding(action: .moveRight, keyCode: UInt32(kVK_RightArrow), modifiers: defaultModifiers),
        HotKeyBinding(action: .moveUp, keyCode: UInt32(kVK_UpArrow), modifiers: defaultModifiers),
        HotKeyBinding(action: .moveDown, keyCode: UInt32(kVK_DownArrow), modifiers: defaultModifiers),
        HotKeyBinding(action: .snapPosition, keyCode: UInt32(kVK_Space), modifiers: defaultModifiers),
        HotKeyBinding(action: .scrollAnswerUp, keyCode: UInt32(kVK_ANSI_LeftBracket), modifiers: defaultModifiers),
        HotKeyBinding(action: .scrollAnswerDown, keyCode: UInt32(kVK_ANSI_RightBracket), modifiers: defaultModifiers),
        HotKeyBinding(action: .askRecentAudio, keyCode: UInt32(kVK_ANSI_V), modifiers: defaultModifiers),
        HotKeyBinding(action: .toggleCompactBar, keyCode: UInt32(kVK_ANSI_Z), modifiers: defaultModifiers),
        HotKeyBinding(action: .stageScreenshot, keyCode: UInt32(kVK_ANSI_Q), modifiers: defaultModifiers),
        HotKeyBinding(action: .debugScreen, keyCode: UInt32(kVK_ANSI_D), modifiers: defaultModifiers),
        HotKeyBinding(action: .moveNextDisplay, keyCode: UInt32(kVK_ANSI_M), modifiers: defaultModifiers),
        HotKeyBinding(action: .toggleWhisper, keyCode: UInt32(kVK_ANSI_W), modifiers: defaultModifiers),
    ]

    public nonisolated static func binding(for action: GlobalHotKeyAction) -> HotKeyBinding? {
        defaultBindings.first { $0.action == action }
    }

    public nonisolated static func action(forHotKeyID id: UInt32) -> GlobalHotKeyAction? {
        GlobalHotKeyAction(rawValue: id)
    }

    internal nonisolated static var activeRegistryEntryCount: Int {
        carbonHotKeyRegistry.withLock { $0.services.count }
    }

    internal nonisolated static func lookupService(forToken token: UInt) -> CarbonHotKeyService? {
        carbonHotKeyRegistry.withLock { $0.services[token]?.service }
    }

    private final class RegistrationBox: @unchecked Sendable {
        struct State: @unchecked Sendable {
            var registryToken: UInt?
            var eventHandlerRef: EventHandlerRef?
            var hotKeyRefs: [EventHotKeyRef] = []
        }

        let lock = OSAllocatedUnfairLock(initialState: State())

        var count: Int {
            lock.withLock { $0.hotKeyRefs.count }
        }

        var activeToken: UInt? {
            lock.withLock { $0.registryToken }
        }

        func store(_ nextState: State) {
            lock.withLock { state in
                state = nextState
            }
        }

        func unregisterAll() {
            let previous: State = lock.withLock { state in
                let old = state
                state = State()
                return old
            }

            if let token = previous.registryToken {
                carbonHotKeyRegistry.withLock { registry in
                    _ = registry.services.removeValue(forKey: token)
                }
            }

            guard previous.eventHandlerRef != nil || !previous.hotKeyRefs.isEmpty else {
                return
            }

            let teardownCarbonRefs: @Sendable () -> Void = {
                for hotKeyRef in previous.hotKeyRefs {
                    _ = UnregisterEventHotKey(hotKeyRef)
                }
                if let handlerRef = previous.eventHandlerRef {
                    _ = RemoveEventHandler(handlerRef)
                }
            }

            if Thread.isMainThread {
                teardownCarbonRefs()
            } else {
                // HIToolbox registration/removal APIs must run on the main thread.
                DispatchQueue.main.async(execute: teardownCarbonRefs)
            }
        }
    }

    private static let logger = Logger(subsystem: "com.interviewmate.platform", category: "CarbonHotKeyService")

    private let registrationBox = RegistrationBox()
    private let registerHotKeyFn: RegisterHotKeyClosure
    private var handler: (@MainActor (GlobalHotKeyAction) -> Void)?

    public private(set) var registeredActions: Set<GlobalHotKeyAction> = []
    public private(set) var conflictedActions: [GlobalHotKeyAction: OSStatus] = [:]

    public var registeredHotKeyCount: Int {
        registrationBox.count
    }

    internal var activeRegistryToken: UInt? {
        registrationBox.activeToken
    }

    public convenience init() {
        self.init { keyCode, modifiers, hotKeyID, target, outRef in
            RegisterEventHotKey(keyCode, modifiers, hotKeyID, target, 0, outRef)
        }
    }

    internal init(registerHotKeyFn: @escaping RegisterHotKeyClosure) {
        self.registerHotKeyFn = registerHotKeyFn
    }

    deinit {
        registrationBox.unregisterAll()
    }

    public func registerDefaults(handler: @escaping @MainActor (GlobalHotKeyAction) -> Void) throws {
        unregisterAll()
        self.handler = handler

        let token = Self.allocateRegistryToken(for: self)

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var installedHandler: EventHandlerRef?
        let userData = UnsafeMutableRawPointer(bitPattern: token)
        let installStatus = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyTrampoline,
            1,
            &eventSpec,
            userData,
            &installedHandler
        )
        guard installStatus == noErr, let eventHandlerRef = installedHandler else {
            Self.removeRegistryToken(token)
            self.handler = nil
            throw PlatformError.hotKeyRegistrationFailed(installStatus)
        }

        var registeredRefs: [EventHotKeyRef] = []
        registeredRefs.reserveCapacity(Self.defaultBindings.count)
        var succeededActions = Set<GlobalHotKeyAction>()
        var conflicts: [GlobalHotKeyAction: OSStatus] = [:]
        var lastErrorStatus: OSStatus = noErr

        for binding in Self.defaultBindings {
            let hotKeyID = EventHotKeyID(
                signature: Self.hotKeySignature,
                id: binding.action.rawValue
            )
            var hotKeyRef: EventHotKeyRef?
            let status = registerHotKeyFn(
                binding.keyCode,
                binding.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                &hotKeyRef
            )
            if status == noErr, let createdRef = hotKeyRef {
                registeredRefs.append(createdRef)
                succeededActions.insert(binding.action)
            } else {
                // Skip individual system shortcut collisions without aborting the other hotkeys.
                lastErrorStatus = status
                conflicts[binding.action] = status
                Self.logger.warning(
                    "Skipped conflicting global hotkey \(binding.action.shortcutDisplay, privacy: .public) (\(binding.action.label, privacy: .public)): OSStatus \(status)"
                )
            }
        }

        guard !registeredRefs.isEmpty else {
            Self.removeRegistryToken(token)
            _ = RemoveEventHandler(eventHandlerRef)
            self.handler = nil
            self.registeredActions = []
            self.conflictedActions = conflicts
            throw PlatformError.hotKeyRegistrationFailed(lastErrorStatus)
        }

        self.registeredActions = succeededActions
        self.conflictedActions = conflicts
        registrationBox.store(
            RegistrationBox.State(
                registryToken: token,
                eventHandlerRef: eventHandlerRef,
                hotKeyRefs: registeredRefs
            )
        )
    }

    public func unregisterAll() {
        registrationBox.unregisterAll()
        handler = nil
        registeredActions = []
        conflictedActions = [:]
    }

    /// Invoked on the main actor when a registered Carbon hotkey fires (also callable in tests).
    public func dispatch(_ action: GlobalHotKeyAction) {
        handler?(action)
    }

    // MARK: - Process-Wide Weak Token Registry

    private nonisolated static func allocateRegistryToken(for service: CarbonHotKeyService) -> UInt {
        let weakBox = WeakCarbonHotKeyServiceBox(service)
        return carbonHotKeyRegistry.withLock { registry in
            var token = registry.nextToken
            if token == 0 { token = 1 }
            while registry.services[token] != nil {
                token &+= 1
                if token == 0 { token = 1 }
            }
            registry.nextToken = (token &+ 1 == 0) ? 1 : (token &+ 1)
            registry.services[token] = weakBox
            return token
        }
    }

    private nonisolated static func removeRegistryToken(_ token: UInt) {
        carbonHotKeyRegistry.withLock { registry in
            _ = registry.services.removeValue(forKey: token)
        }
    }
}

private final class WeakCarbonHotKeyServiceBox: @unchecked Sendable {
    weak var service: CarbonHotKeyService?

    init(_ service: CarbonHotKeyService) {
        self.service = service
    }
}

private struct CarbonHotKeyRegistryState: @unchecked Sendable {
    var nextToken: UInt = 1
    var services: [UInt: WeakCarbonHotKeyServiceBox] = [:]
}

private let carbonHotKeyRegistry = OSAllocatedUnfairLock(initialState: CarbonHotKeyRegistryState())

private let carbonHotKeyTrampoline: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr,
          hotKeyID.signature == CarbonHotKeyService.hotKeySignature,
          let action = CarbonHotKeyService.action(forHotKeyID: hotKeyID.id)
    else {
        return OSStatus(eventNotHandledErr)
    }

    let token = UInt(bitPattern: userData)
    guard let service = CarbonHotKeyService.lookupService(forToken: token) else {
        return OSStatus(eventNotHandledErr)
    }

    if Thread.isMainThread {
        MainActor.assumeIsolated {
            service.dispatch(action)
        }
    } else {
        Task { @MainActor in
            service.dispatch(action)
        }
    }
    return noErr
}
