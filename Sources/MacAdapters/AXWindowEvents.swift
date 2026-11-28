// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import ApplicationServices

/// Accessibility notifications about the windows of regular apps: opened, closed, minimized, back from the Dock,
/// moved or resized. Delivered on the main run loop; nothing is polled. Used only while 「自动整理」 is on.
public final class AXWindowEvents {
    public enum Kind: Equatable { case created, destroyed, minimized, deminimized, moved, resized }
    /// Window token ("pid:windowID") when it can still be read.
    public var onEvent: (Kind,String?) -> Void={ _,_ in }
    private var observers: [pid_t:AXObserver]=[:]
    private var workspace: [NSObjectProtocol]=[]
    public private(set) var running=false
    public init() {}

    public func start() {
        guard !running,AXIsProcessTrusted() else { return }
        running=true
        for app in NSWorkspace.shared.runningApplications { watch(app) }
        let nc=NSWorkspace.shared.notificationCenter
        workspace.append(nc.addObserver(forName:NSWorkspace.didLaunchApplicationNotification,object:nil,queue:.main) { [weak self] n in
            guard let app=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            // A new app answers Accessibility only after a moment.
            DispatchQueue.main.asyncAfter(deadline:.now()+1) { self?.watch(app) }
        })
        workspace.append(nc.addObserver(forName:NSWorkspace.didTerminateApplicationNotification,object:nil,queue:.main) { [weak self] n in
            guard let app=n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.unwatch(app.processIdentifier)
            if app.activationPolicy == .regular { self?.onEvent(.destroyed,nil) }
        })
    }
    public func stop() {
        guard running else { return }
        running=false
        for o in workspace { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        workspace=[]
        for pid in Array(observers.keys) { unwatch(pid) }
    }

    private static let appNotifications=[kAXWindowCreatedNotification,kAXWindowMiniaturizedNotification,kAXWindowDeminiaturizedNotification,kAXWindowMovedNotification,kAXWindowResizedNotification]
    private var refcon: UnsafeMutableRawPointer { Unmanaged.passUnretained(self).toOpaque() }

    private func watch(_ app: NSRunningApplication) {
        let pid=app.processIdentifier
        guard running,app.activationPolicy == .regular,pid != getpid(),!app.isTerminated,observers[pid] == nil else { return }
        var created: AXObserver?
        guard AXObserverCreate(pid,axWindowEventsCallback,&created) == .success,let observer=created else { return }
        let element=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element,0.25)
        for name in Self.appNotifications { AXObserverAddNotification(observer,element,name as CFString,refcon) }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element,kAXWindowsAttribute as CFString,&value) == .success,let windows=value as? [AXUIElement] {
            for w in windows.prefix(100) { AXObserverAddNotification(observer,w,kAXUIElementDestroyedNotification as CFString,refcon) }
        }
        CFRunLoopAddSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
        observers[pid]=observer
    }
    private func unwatch(_ pid: pid_t) {
        guard let observer=observers.removeValue(forKey:pid) else { return }
        CFRunLoopRemoveSource(CFRunLoopGetMain(),AXObserverGetRunLoopSource(observer),.commonModes)
    }
    fileprivate func handle(_ observer: AXObserver,_ element: AXUIElement,_ name: String) {
        guard running else { return }
        let kind: Kind
        switch name {
        case kAXWindowCreatedNotification:
            kind = .created
            AXObserverAddNotification(observer,element,kAXUIElementDestroyedNotification as CFString,refcon)
        case kAXUIElementDestroyedNotification: kind = .destroyed
        case kAXWindowMiniaturizedNotification: kind = .minimized
        case kAXWindowDeminiaturizedNotification: kind = .deminimized
        case kAXWindowMovedNotification: kind = .moved
        case kAXWindowResizedNotification: kind = .resized
        default: return
        }
        onEvent(kind,kind == .destroyed ? nil : Self.token(element))
    }

    private typealias GetWindow = @convention(c) (AXUIElement,UnsafeMutablePointer<UInt32>) -> Int32
    private static let getWindow: GetWindow? = {
        guard let library=dlopen(nil,RTLD_LAZY),let symbol=dlsym(library,"_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol,to:GetWindow.self)
    }()
    /// "pid:windowID", the token AXWindows uses.
    public static func token(_ element: AXUIElement) -> String? {
        var pid: pid_t=0, id: UInt32=0
        guard AXUIElementGetPid(element,&pid) == .success,let getWindow,getWindow(element,&id) == 0,id>0 else { return nil }
        return "\(pid):\(id)"
    }
    /// The focused window of the frontmost app.
    public static func focusedWindowToken() -> String? {
        guard AXIsProcessTrusted(),let app=NSWorkspace.shared.frontmostApplication,app.processIdentifier != getpid() else { return nil }
        let element=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(element,0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element,kAXFocusedWindowAttribute as CFString,&value) == .success,let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return token(value as! AXUIElement)
    }
}

private func axWindowEventsCallback(_ observer: AXObserver,_ element: AXUIElement,_ name: CFString,_ refcon: UnsafeMutableRawPointer?) {
    guard let refcon else { return }
    Unmanaged<AXWindowEvents>.fromOpaque(refcon).takeUnretainedValue().handle(observer,element,name as String)
}
