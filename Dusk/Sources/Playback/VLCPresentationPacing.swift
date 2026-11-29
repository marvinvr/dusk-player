import Foundation
import QuartzCore

/// Vsync pacing for libvlc's native OpenGL ES view, the surface VLCKit uses
/// whenever a subtitle is drawn (the raw Metal path cannot composite cues).
/// One process-wide state, because the hook in `DuskVLCNativePresentPacing`
/// replaces one method of one libvlc class. The engine that configured it last
/// owns it, and only the owner can turn it off.
///
/// Unlike the Metal path there is no presented-time feedback here (EAGL has
/// no presented handler), so this surface cannot be measured or recovered,
/// only paced. See `VideoPresentationCadence.swift`.
enum VLCNativePresentPacing {
    static let pacing = VideoPresentationPacing()

    private static let lock = NSLock()
    nonisolated(unsafe) private static var owner: ObjectIdentifier?
    nonisolated(unsafe) private static var installState: Bool?

    /// Whether the hook is in (tvOS, a VLCKit build with the expected view).
    static var isInstalled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return installState == true
    }

    private static func installIfNeeded() -> Bool {
        lock.lock()
        if let installState {
            lock.unlock()
            return installState
        }
        lock.unlock()
        let installed = DuskVLCNativePresentPacing.install { now in
            VLCNativePresentPacing.pacing.presentation(submitted: now, now: now)?.presentTime ?? 0
        }
        lock.lock()
        installState = installed
        lock.unlock()
        return installed
    }

    static func configure(owner newOwner: AnyObject, framePeriod: CFTimeInterval?, enabled: Bool) {
        let installed = enabled && installIfNeeded()
        lock.lock()
        let changedOwner = owner != ObjectIdentifier(newOwner)
        owner = ObjectIdentifier(newOwner)
        lock.unlock()
        if changedOwner { pacing.reset() }
        pacing.configure(grid: installed ? .shared : nil, framePeriod: framePeriod, enabled: installed)
    }

    static func release(owner releasing: AnyObject) {
        lock.lock()
        guard owner == ObjectIdentifier(releasing) else {
            lock.unlock()
            return
        }
        owner = nil
        lock.unlock()
        pacing.configure(grid: nil, framePeriod: nil, enabled: false)
        pacing.reset()
    }

    static func isOwned(by candidate: AnyObject) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return owner == ObjectIdentifier(candidate)
    }
}
