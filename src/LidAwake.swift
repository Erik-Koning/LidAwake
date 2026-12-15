// LidAwake — menu bar toggle for lid-closed operation.
//
// Reads its state from pmset every time it draws, so toggling from the terminal
// and toggling from the menu can never drift apart. The app is also the watcher:
// while it runs it locks the screen when the lid closes and switches LidAwake
// off at the battery floor or when the Mac gets too hot. Nothing else does
// that job, so the app turns LidAwake off whenever it quits (from the menu, or
// at logout, restart and shutdown) instead of leaving sleep disabled with
// nobody watching.
//
// Separately from the toggle, the app keeps the Mac from idle-sleeping
// while it's on AC power with the lid open, so a locked screen (hot corner,
// ⌃⌘Q) or a dark display doesn't drop the network or remote sessions. The toggle
// only decides what happens when the lid closes.
import Cocoa
import IOKit
import IOKit.ps
import IOKit.pwr_mgt

let home = NSHomeDirectory() as NSString
let cliPath = home.appendingPathComponent(".local/bin/lidawake")
let lockHelperPath = home.appendingPathComponent(".local/bin/lidawake-lock")

/// The CLI's state directory. The CLI runs with our environment, so this
/// resolves to the same place as its ${XDG_STATE_HOME:-$HOME/.local/state}.
let stateDir: NSString = {
    let xdg = ProcessInfo.processInfo.environment["XDG_STATE_HOME"] ?? ""
    let base = xdg.isEmpty ? home.appendingPathComponent(".local/state") : xdg
    return (base as NSString).appendingPathComponent("lidawake") as NSString
}()
let savedEnergyModePath = stateDir.appendingPathComponent("saved-energy-mode")
let logPath = stateDir.appendingPathComponent("watcher.log")

let lidCheckInterval: TimeInterval = 2
let limitsCheckInterval: TimeInterval = 60
let batteryFloor = 15   // %. The CLI's BATTERY_FLOOR only prints it: keep the two in sync.
let maxBatteryTemperature = 40.0   // °C. The CLI's MAX_BATTERY_TEMP only prints it: keep the two in sync.

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

// MARK: - Shelling out

@discardableResult
func capture(_ launchPath: String, _ arguments: [String]) -> (status: Int32, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: launchPath)
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    do { try process.run() } catch { return (-1, "\(error)") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

/// Run the CLI, which owns every change to pmset and the saved Energy Mode.
@discardableResult
func lidawake(_ arguments: String...) -> (status: Int32, output: String) {
    capture("/bin/bash", [cliPath] + arguments)
}

func log(_ message: String) {
    let stamp = DateFormatter()
    stamp.dateFormat = "yyyy-MM-dd HH:mm:ss"
    let entry = Data("\(stamp.string(from: Date())) \(message.trimmed)\n".utf8)
    try? FileManager.default.createDirectory(atPath: stateDir as String, withIntermediateDirectories: true)
    if let handle = FileHandle(forWritingAtPath: logPath) {
        handle.seekToEndOfFile()
        handle.write(entry)
        handle.closeFile()
    } else {
        FileManager.default.createFile(atPath: logPath, contents: entry)
    }
}

func notify(_ title: String, _ body: String) {
    capture("/usr/bin/osascript", ["-e", "display notification \"\(body)\" with title \"\(title)\""])
}

// MARK: - System state

func sleepIsDisabled() -> Bool {
    capture("/usr/bin/pmset", ["-g"]).output
        .split(separator: "\n")
        .first { $0.contains("SleepDisabled") }?
        .split(whereSeparator: { $0 == " " || $0 == "\t" }).last == "1"   // pmset pads with tabs
}

/// Whether the Mac is drawing from its battery right now (pmset's "Now drawing from").
func onBatteryPower() -> Bool {
    let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
    return IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?
        == kIOPMBatteryPowerKey
}

/// Charge of the internal battery, or nil on a Mac without one.
func batteryPercent() -> Int? {
    guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef],
          let first = sources.first,
          let description = IOPSGetPowerSourceDescription(blob, first)?
              .takeUnretainedValue() as? [String: Any],
          let current = description[kIOPSCurrentCapacityKey] as? Int,
          let max = description[kIOPSMaxCapacityKey] as? Int, max > 0
    else { return nil }
    return Int((Double(current) / Double(max) * 100).rounded())
}

/// Energy Mode (lowpowermode) for the source currently in use.
func energyModeIsLow() -> Bool {
    let wanted = onBatteryPower() ? "Battery Power:" : "AC Power:"
    var inBlock = false
    for line in capture("/usr/bin/pmset", ["-g", "custom"]).output.split(separator: "\n") {
        if line.hasSuffix("Power:") { inBlock = line.hasPrefix(wanted); continue }
        if inBlock, line.contains("lowpowermode") { return line.hasSuffix("1") }
    }
    return false
}

/// Whether 'on' should also force Energy Mode: Low. Shared with the CLI via the
/// app's own defaults domain; unset counts as on.
func lowPowerPreferred() -> Bool {
    UserDefaults.standard.object(forKey: "LowPowerWhenOn") as? Bool ?? true
}

func lidIsClosed() -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    let property = IORegistryEntryCreateCFProperty(
        root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
    return (property?.takeRetainedValue() as? Bool) ?? false
}

func powerSummary() -> String {
    let source = onBatteryPower() ? "battery" : "AC power"
    return batteryPercent().map { "\(source) · \($0)%" } ?? source
}

/// Battery temperature in °C, or nil on a Mac without a battery. AppleSmartBattery
/// reports hundredths of a degree (2975 = 29.75 °C).
func batteryTemperature() -> Double? {
    let battery = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
    guard battery != 0 else { return nil }
    defer { IOObjectRelease(battery) }
    guard let raw = IORegistryEntryCreateCFProperty(
              battery, "Temperature" as CFString, kCFAllocatorDefault, 0)?
              .takeRetainedValue() as? Int, raw > 0
    else { return nil }
    return Double(raw) / 100
}

func formatCelsius(_ degrees: Double) -> String {
    String(format: "%.1f°C", degrees)
}

/// macOS's own reading of heat across every sensor, the chip included, which
/// heats up well before the battery does. Serious means it's throttling hard.
func thermalPressureIsHigh() -> Bool {
    switch ProcessInfo.processInfo.thermalState {
    case .serious, .critical: return true
    default: return false
    }
}

func thermalStateName() -> String {
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: return "normal"
    case .fair: return "warm"
    case .serious: return "hot"
    case .critical: return "critical"
    @unknown default: return "unknown"
    }
}

func temperatureSummary() -> String {
    let thermal = "thermal \(thermalStateName())"
    return batteryTemperature().map { "battery \(formatCelsius($0)) · \(thermal)" } ?? thermal
}

/// Why LidAwake should switch itself off right now, or nil if it shouldn't:
/// a log line, and the start of the notification.
func autoOffReason() -> (log: String, notice: String)? {
    if onBatteryPower(), let percent = batteryPercent(), percent <= batteryFloor {
        return ("battery \(percent)% <= \(batteryFloor)%", "Battery at \(percent)%")
    }
    if let degrees = batteryTemperature(), degrees >= maxBatteryTemperature {
        return ("battery temperature \(formatCelsius(degrees)) >= \(formatCelsius(maxBatteryTemperature))",
                "Battery at \(formatCelsius(degrees))")
    }
    if thermalPressureIsHigh() {
        return ("thermal state \(thermalStateName())", "The Mac is overheating")
    }
    return nil
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var timers: [Timer] = []
    private var noNap: NSObjectProtocol?
    private var thermalObserver: NSObjectProtocol?
    private var lidWasClosed = false
    private var restoreFailed = false
    /// Our PreventUserIdleSystemSleep assertion while on AC with the lid open, else nil.
    private var awakeOnACAssertion: IOPMAssertionID?
    private var awakeOnACFailed = false   // log a failure once, not every 2 s

    private let toggleItem = NSMenuItem(
        title: "Stay awake with lid closed", action: #selector(toggle), keyEquivalent: "")
    private let lowPowerItem = NSMenuItem(
        title: "Low Power Mode while on", action: #selector(toggleLowPower), keyEquivalent: "")
    private let headerItem = NSMenuItem(title: "Lid Awake", action: nil, keyEquivalent: "")
    private let autoOffItem = NSMenuItem(
        title: "Auto-off below \(batteryFloor)% on battery", action: nil, keyEquivalent: "")
    private let heatOffItem = NSMenuItem(
        title: "Auto-off at \(Int(maxBatteryTemperature))°C battery or when overheating",
        action: nil, keyEquivalent: "")
    private let awakeOnACItem = NSMenuItem(
        title: "Always awake on AC power with lid open", action: nil, keyEquivalent: "")
    private let lidItem = NSMenuItem(title: "Lid: —", action: nil, keyEquivalent: "")
    private let powerItem = NSMenuItem(title: "Power: —", action: nil, keyEquivalent: "")
    private let temperatureItem = NSMenuItem(title: "Temperature: —", action: nil, keyEquivalent: "")
    private let energyItem = NSMenuItem(title: "Energy Mode: —", action: nil, keyEquivalent: "")
    private let quitItem = NSMenuItem(title: "Quit LidAwake", action: #selector(quit), keyEquivalent: "q")

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "lidawake"   // remembers where the user drags it
        buildMenu()
        statusItem.menu = menu
        menu.delegate = self
        refresh()

        // App Nap can hold a background app's timers back for minutes, and the
        // lid lock has to fire within seconds. This opts out of App Nap without
        // a sleep assertion of its own. The only one the app takes is
        // keepAwakeOnAC's, and only on AC with the lid open.
        noNap = ProcessInfo.processInfo.beginActivity(
            options: .userInitiatedAllowingIdleSystemSleep,
            reason: "Locks the screen when the lid closes")

        // Start from the lid's current position, so launching with the lid
        // already shut (an external display, or a relaunch) doesn't lock.
        lidWasClosed = lidIsClosed()
        keepAwakeOnAC()
        checkLimitsAndEnergyMode()

        timers = [
            repeating(every: 10) { $0.refreshIcon(on: sleepIsDisabled()) },
            repeating(every: lidCheckInterval) { $0.checkLid(); $0.keepAwakeOnAC() },
            repeating(every: limitsCheckInterval) { $0.checkLimitsAndEnergyMode() },
        ]

        // The chip can go from warm to throttling within a minute, so don't
        // wait for the next timer when macOS reports a change.
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.checkLimitsAndEnergyMode()
        }
    }

    // Logout, restart and shutdown end up here too. Once the app is gone nothing
    // locks on lid close or watches the battery and temperature, so don't leave
    // sleep disabled.
    // (The AC assertion needs no cleanup: macOS drops it when the process exits.)
    func applicationWillTerminate(_ notification: Notification) {
        guard sleepIsDisabled() else { return }
        let result = lidawake("off")
        log("app quitting, switched lidawake off\n\(result.output)"
            + (result.status == 0 ? "" : "\nswitching off failed"))
    }

    /// A timer that also fires while the menu is open (.common run loop modes).
    private func repeating(every seconds: TimeInterval, _ body: @escaping (AppDelegate) -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            if let self { body(self) }
        }
        timer.tolerance = seconds / 10
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func buildMenu() {
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(.separator())

        toggleItem.target = self
        menu.addItem(toggleItem)
        lowPowerItem.target = self
        menu.addItem(lowPowerItem)
        menu.addItem(.separator())

        for item in [lidItem, powerItem, temperatureItem, energyItem, autoOffItem, heatOffItem, awakeOnACItem] {
            item.isEnabled = false
            menu.addItem(item)
        }
        menu.addItem(.separator())

        let lockNow = NSMenuItem(title: "Lock Screen Now", action: #selector(lockNow), keyEquivalent: "l")
        lockNow.target = self
        menu.addItem(lockNow)

        quitItem.target = self
        menu.addItem(quitItem)
    }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    private func refreshIcon(on: Bool) {
        guard let button = statusItem.button else { return }

        let symbol = on ? "bolt.fill" : "moon.zzz.fill"
        let label = on ? "Lid Awake: on" : "Lid Awake: off"
        if let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label) {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil          // very old SF Symbols set — fall back to text
            button.title = on ? "◉" : "◌"
        }
        button.toolTip = label
    }

    private func refresh() {
        let on = sleepIsDisabled()
        refreshIcon(on: on)

        headerItem.attributedTitle = NSAttributedString(
            string: on ? "Lid Awake — ON" : "Lid Awake — off",
            attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.smallSystemFontSize)])
        toggleItem.state = on ? .on : .off
        lowPowerItem.state = lowPowerPreferred() ? .on : .off
        lidItem.title = "Lid: \(lidIsClosed() ? "closed" : "open")"
        powerItem.title = "Power: \(powerSummary())"
        temperatureItem.title = "Temperature: \(temperatureSummary())"
        energyItem.title = "Energy Mode: \(energyModeIsLow() ? "Low" : "Automatic")"
        quitItem.title = on ? "Turn Off and Quit LidAwake" : "Quit LidAwake"
    }

    // MARK: Watching

    /// Lock the moment the lid shuts while LidAwake is on.
    private func checkLid() {
        let closed = lidIsClosed()
        defer { lidWasClosed = closed }
        guard closed, !lidWasClosed, sleepIsDisabled() else { return }
        log("lid closed, locking")
        if capture(lockHelperPath, []).status != 0 {
            capture("/usr/bin/pmset", ["displaysleepnow"])
        }
    }

    /// On AC power with the lid open, never idle-sleep, whatever the toggle says,
    /// so a locked screen or a dark display keeps the network and remote
    /// sessions up. The display still sleeps on its own timer. This assertion
    /// doesn't stop lid-close sleep (the toggle decides that) or a manual Sleep,
    /// and it's released on battery, where normal idle sleep applies.
    private func keepAwakeOnAC() {
        let wanted = !onBatteryPower() && !lidIsClosed()
        if wanted, awakeOnACAssertion == nil {
            var id = IOPMAssertionID(0)
            let status = IOPMAssertionCreateWithName(
                kIOPMAssertionTypePreventUserIdleSystemSleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn),
                "LidAwake: on AC power with the lid open" as CFString,
                &id)
            if status == kIOReturnSuccess {
                awakeOnACAssertion = id
                awakeOnACFailed = false
                log("on AC with lid open, preventing idle sleep")
            } else if !awakeOnACFailed {
                awakeOnACFailed = true
                log("couldn't create the idle-sleep assertion (IOReturn \(status))")
            }
        } else if !wanted, let id = awakeOnACAssertion {
            IOPMAssertionRelease(id)
            awakeOnACAssertion = nil
            log("on battery or lid closed, idle sleep allowed again")
        }
    }

    /// On battery at or under the floor, or with the battery or the Mac too hot,
    /// switch LidAwake off. And if sleep was re-enabled behind our back (a manual
    /// 'pmset disablesleep 0'), put back the Energy Mode that 'on' saved, since
    /// 'off' never got to.
    private func checkLimitsAndEnergyMode() {
        if sleepIsDisabled() {
            restoreFailed = false
            guard let reason = autoOffReason() else { return }
            let result = lidawake("off")
            log("\(reason.log), switching lidawake off\n\(result.output)"
                + (result.status == 0 ? "" : "\nauto-off failed"))
            if result.status == 0 {
                notify("LidAwake switched off", "\(reason.notice). Normal sleep restored.")
            } else {
                notify("LidAwake couldn't switch off",
                       "\(reason.notice). Sleep is still disabled: open the LidAwake menu.")
            }
            refresh()
        // 'on' saves before it forces and 'off' restores before re-enabling
        // sleep, so a saved Energy Mode with sleep enabled means someone else did it.
        } else if !restoreFailed, FileManager.default.fileExists(atPath: savedEnergyModePath) {
            let result = lidawake("off")
            log("sleep re-enabled outside lidawake, restoring Energy Mode\n\(result.output)"
                + (result.status == 0 ? "" : "\nEnergy Mode restore failed"))
            restoreFailed = result.status != 0
        }
    }

    // MARK: Actions

    @objc private func toggle() {
        let result = lidawake("toggle")
        if result.status != 0 { presentFailure(result.output) }
        refresh()
    }

    @objc private func toggleLowPower() {
        let result = lidawake("lowpower", lowPowerPreferred() ? "off" : "on")
        if result.status != 0 { presentFailure(result.output) }
        refresh()
    }

    @objc private func lockNow() {
        capture(lockHelperPath, [])
    }

    @objc private func quit() {
        if sleepIsDisabled() {
            let result = lidawake("off")
            log("quit from the menu, switching lidawake off\n\(result.output)")
            if result.status != 0, !confirmQuitWhileOn(result.output) {
                refresh()
                return
            }
        }
        NSApp.terminate(nil)
    }

    /// Asked when 'off' failed on the way out. Returns true to quit anyway.
    private func confirmQuitWhileOn(_ details: String) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = "Couldn't turn LidAwake off"
        alert.informativeText = """
            If you quit now, the Mac still won't sleep, but nothing will lock \
            the screen when the lid closes or switch LidAwake off at \(batteryFloor)% \
            battery or when the Mac gets too hot.

            Details:
            \(details.trimmed)
            """
        alert.addButton(withTitle: "Keep Running")
        alert.addButton(withTitle: "Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func presentFailure(_ details: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn't change the lid setting"
        alert.informativeText = """
            Changing sleep behaviour needs root, which the menu bar app gets \
            through a passwordless sudo rule. That rule looks to be missing.

            Reinstall it with:
            sudo install -m 0440 -o root -g wheel \
            ~/.local/share/lidawake/sudoers.lidawake /etc/sudoers.d/lidawake

            Details:
            \(details.trimmed)
            """
        alert.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
