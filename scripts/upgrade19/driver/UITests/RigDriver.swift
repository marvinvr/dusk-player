import XCTest

/// Command-file UI driver for the 1.9 upgrade rig.
///
/// `rig.py ui <sim> <op> …` writes `cmd-<n>.json` into the directory named by
/// `UPGRADE19_DIR` (xcodebuild: `TEST_RUNNER_UPGRADE19_DIR`); this test runs
/// each command against the running Dusk and answers in `res-<n>.json`.
/// The simulator reaches the host file system, so no other channel is needed.
///
/// Dusk is attached by bundle id and never launched here: XCTest terminates
/// apps it launched when the test ends, and the rig needs Dusk to survive the
/// driver (it shuts the simulator down itself before cloning).
final class RigDriver: XCTestCase {
    /// Resolved again for every command: the rig relaunches Dusk between
    /// commands, and an instance resolved earlier keeps the old process.
    private var app = XCUIApplication(bundleIdentifier: "com.dusk-player.app")
    private var directory: URL!

    func testServe() throws {
        continueAfterFailure = true
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["UPGRADE19_DIR"], "UPGRADE19_DIR not set")
        directory = URL(fileURLWithPath: path, isDirectory: true)
        try "ready".write(to: directory.appendingPathComponent("driver.ready"), atomically: true, encoding: .utf8)
        var next = 1
        var idleSince = Date()
        while Date().timeIntervalSince(idleSince) < 4 * 3600 {
            let command = directory.appendingPathComponent("cmd-\(next).json")
            guard let data = try? Data(contentsOf: command),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                Thread.sleep(forTimeInterval: 0.2)
                continue
            }
            idleSince = Date()
            var result: [String: Any]
            let op = object["op"] as? String ?? ""
            if op == "quit" {
                respond(next, ["ok": true])
                return
            }
            app = XCUIApplication(bundleIdentifier: "com.dusk-player.app")
            do {
                result = try run(op, object)
                result["ok"] = true
            } catch {
                result = ["ok": false, "error": "\(error)"]
            }
            respond(next, result)
            next += 1
        }
    }

    private func respond(_ number: Int, _ result: [String: Any]) {
        let url = directory.appendingPathComponent("res-\(number).json")
        let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
        try? data.write(to: url, options: .atomic)
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    // MARK: Commands

    private func run(_ op: String, _ c: [String: Any]) throws -> [String: Any] {
        switch op {
        case "ping":
            return ["state": app.state.rawValue]
        case "activate":
            app.activate()
            return ["state": app.state.rawValue]
        case "tree":
            return ["tree": app.debugDescription]
        case "elements":
            return ["elements": elements()]
        case "wait":
            let element = try query(c)
            let timeout = c["timeout"] as? Double ?? 10
            if c["gone"] as? Bool == true {
                let gone = NSPredicate(format: "exists == false")
                let expectation = XCTNSPredicateExpectation(predicate: gone, object: element)
                let outcome = XCTWaiter.wait(for: [expectation], timeout: timeout)
                guard outcome == .completed else { throw Failure(description: "still there: \(c)") }
                return [:]
            }
            guard element.waitForExistence(timeout: timeout) else { throw Failure(description: "not found: \(c)") }
            return describe(element)
        case "tap":
            let element = try query(c)
            guard element.waitForExistence(timeout: c["timeout"] as? Double ?? 10) else {
                throw Failure(description: "not found: \(c)")
            }
            #if os(tvOS)
            throw Failure(description: "tvOS has no tap; use focus + remote")
            #else
            if element.isHittable {
                element.tap()
            } else if c["force"] as? Bool == true {
                element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            } else {
                // Off screen in a list: the caller scrolls and tries again.
                throw Failure(description: "not hittable: \(c)")
            }
            return describe(element)
            #endif
        case "tapxy":
            #if os(tvOS)
            throw Failure(description: "tvOS has no tap")
            #else
            let x = c["x"] as? Double ?? 0.5, y = c["y"] as? Double ?? 0.5
            app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
            return [:]
            #endif
        case "tappoint":
            #if os(tvOS)
            throw Failure(description: "tvOS has no tap")
            #else
            // Absolute point coordinates, as `elements` reports frames.
            let x = c["x"] as? Double ?? 0, y = c["y"] as? Double ?? 0
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: x, dy: y)).tap()
            return [:]
            #endif
        case "type":
            let text = c["text"] as? String ?? ""
            if c["label"] != nil || c["identifier"] != nil {
                let element = try query(c)
                guard element.waitForExistence(timeout: 10) else { throw Failure(description: "not found: \(c)") }
                #if !os(tvOS)
                element.tap()
                #endif
                element.typeText(text)
            } else {
                app.typeText(text)
            }
            return [:]
        case "swipe":
            #if os(tvOS)
            throw Failure(description: "tvOS has no swipe; use remote")
            #else
            let element = (c["label"] != nil || c["identifier"] != nil) ? try query(c) : app
            switch c["dir"] as? String ?? "up" {
            case "up": element.swipeUp()
            case "down": element.swipeDown()
            case "left": element.swipeLeft()
            default: element.swipeRight()
            }
            return [:]
            #endif
        case "remote":
            #if os(tvOS)
            let names = (c["buttons"] as? [String]) ?? [c["button"] as? String ?? "select"]
            for name in names {
                let button: XCUIRemote.Button
                switch name {
                case "up": button = .up
                case "down": button = .down
                case "left": button = .left
                case "right": button = .right
                case "menu": button = .menu
                case "playpause": button = .playPause
                case "home": button = .home
                default: button = .select
                }
                XCUIRemote.shared.press(button)
                Thread.sleep(forTimeInterval: c["gap"] as? Double ?? 0.4)
            }
            return c["report"] as? Bool == true ? ["focused": focusedDescription()] : [:]
            #else
            throw Failure(description: "remote is tvOS only")
            #endif
        case "focused":
            return ["focused": focusedDescription()]
        default:
            throw Failure(description: "unknown op \(op)")
        }
    }

    /// `label` (exact, or `contains` true), `identifier`, `type`
    /// (button, staticText, cell, textField, secureTextField, switch, any),
    /// `index` among the matches.
    private func query(_ c: [String: Any]) throws -> XCUIElement {
        let type: XCUIElement.ElementType
        switch c["type"] as? String ?? "any" {
        case "button": type = .button
        case "staticText": type = .staticText
        case "cell": type = .cell
        case "textField": type = .textField
        case "secureTextField": type = .secureTextField
        case "switch": type = .switch
        case "tab": type = .tab
        case "image": type = .image
        default: type = .any
        }
        var q = app.descendants(matching: type)
        if let identifier = c["identifier"] as? String {
            q = q.matching(identifier: identifier)
        }
        if let label = c["label"] as? String {
            let predicate = c["contains"] as? Bool == true
                ? NSPredicate(format: "label CONTAINS[c] %@", label)
                : NSPredicate(format: "label == %@", label)
            q = q.matching(predicate)
        }
        return q.element(boundBy: c["index"] as? Int ?? 0)
    }

    private func describe(_ element: XCUIElement) -> [String: Any] {
        guard element.exists else { return ["exists": false] }
        let f = element.frame
        return ["exists": true, "label": element.label, "identifier": element.identifier,
                "frame": [f.minX, f.minY, f.width, f.height]]
    }

    private func elements() -> [[String: Any]] {
        let snapshot: XCUIElementSnapshot
        do { snapshot = try app.snapshot() } catch { return [] }
        var out: [[String: Any]] = []
        func walk(_ s: XCUIElementSnapshot, depth: Int) {
            let interesting: Set<XCUIElement.ElementType> = [
                .button, .staticText, .cell, .textField, .secureTextField, .switch, .tab, .link, .image,
            ]
            if interesting.contains(s.elementType), !(s.label.isEmpty && s.identifier.isEmpty) {
                let f = s.frame
                var row: [String: Any] = ["type": s.elementType.rawValue, "label": s.label,
                                          "frame": [Int(f.minX), Int(f.minY), Int(f.width), Int(f.height)]]
                if !s.identifier.isEmpty { row["identifier"] = s.identifier }
                if let value = s.value as? String, !value.isEmpty { row["value"] = value }
                if s.isSelected { row["selected"] = true }
                #if os(tvOS)
                if s.hasFocus { row["focused"] = true }
                #endif
                out.append(row)
            }
            for child in s.children { walk(child, depth: depth + 1) }
        }
        walk(snapshot, depth: 0)
        return out
    }

    /// One snapshot walk: a `hasFocus` predicate query over a large tvOS
    /// tree times out, and XCTest ends the test on that.
    private func focusedDescription() -> [String: Any] {
        #if os(tvOS)
        guard let root = try? app.snapshot() else { return ["exists": false] }
        var stack = [root]
        var best: XCUIElementSnapshot?
        while let node = stack.popLast() {
            if node.hasFocus {
                // The innermost focused element carrying a label.
                if best == nil || !node.label.isEmpty { best = node }
            }
            stack.append(contentsOf: node.children)
        }
        guard let focused = best else { return ["exists": false] }
        let f = focused.frame
        return ["exists": true, "label": focused.label, "identifier": focused.identifier,
                "frame": [f.minX, f.minY, f.width, f.height]]
        #else
        return [:]
        #endif
    }
}
