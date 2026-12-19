import AppKit
import FreefallCore
import FreefallKit

// Existing FreefallClient imports keep the same API. The practice app gets
// the runner but not the ability to observe or act on real applications.
public typealias TogetherRunner = FreefallKit.TogetherRunner
public typealias TogetherWorld = FreefallKit.TogetherWorld
public typealias TogetherTarget = FreefallKit.TogetherTarget
public typealias TogetherLocation = FreefallKit.TogetherLocation
public typealias TogetherSight = FreefallKit.TogetherSight
public typealias TogetherAct = FreefallKit.TogetherAct
public typealias TogetherHooks = FreefallKit.TogetherHooks

extension TogetherRunner {
    /// Follow the app in front. Nothing is captured and no window is read.
    public func start() {
        guard cancelObservation == nil else { return }
        let center = NSWorkspace.shared.notificationCenter
        let observer = center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            self.send(.front(self.world.frontApp()))
        }
        cancelObservation = { center.removeObserver(observer) }
        send(.front(world.frontApp()))
    }
}
