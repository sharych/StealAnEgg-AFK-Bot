import Cocoa
import ScreenCaptureKit
import Carbon
import ApplicationServices

// Completely isolated Tundra AFK (F9) & Bat Switch Only (F10) module for macOS 14+.
// Does not share state, ScreenCaptureKit scanner, CGEvent helpers, or UserDefaults keys with Fishing/Treadmill.

@available(macOS 14.0, *)
private struct TundraSettings {
    var scanEnabled: Bool
    var scanMode: Int // 0 = Auto (HP Red + Vibrant), 1 = HP Red Only, 2 = Custom Color
    var customR: Int
    var customG: Int
    var customB: Int
    var colorTol: Int
    var batCycleEnabled: Bool
    var batSlots: String
    var batSwingsPerSlot: Int
    var batSwingDelayMs: Int
    var batSwitchDelayMs: Int
    var batOnlyAutoClick: Bool
    var patrolEnabled: Bool
    var idleSec: Int
    var moveHoldMs: Int
    var jumpEnabled: Bool

    static let defaults = TundraSettings(
        scanEnabled: true,
        scanMode: 0,
        customR: 220,
        customG: 55,
        customB: 55,
        colorTol: 40,
        batCycleEnabled: true,
        batSlots: "1,3,4,5",
        batSwingsPerSlot: 1,
        batSwingDelayMs: 160,
        batSwitchDelayMs: 85,
        batOnlyAutoClick: false,
        patrolEnabled: true,
        idleSec: 30,
        moveHoldMs: 450,
        jumpEnabled: false
    )
}

@available(macOS 14.0, *)
private final class TundraScreenScanner {
    private let displayLock = NSLock()
    private var cachedDisplay: SCDisplay?

    private func getDisplay() async throws -> SCDisplay? {
        displayLock.lock()
        let cached = cachedDisplay
        displayLock.unlock()
        if let cached = cached { return cached }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        guard let found = content.displays.first(where: { $0.displayID == mainID }) ?? content.displays.first else {
            return nil
        }
        displayLock.lock()
        cachedDisplay = found
        displayLock.unlock()
        return found
    }

    private func resetDisplayCache() {
        displayLock.lock()
        cachedDisplay = nil
        displayLock.unlock()
    }

    func captureRectSRGB(_ rect: CGRect, outWidth: Int, outHeight: Int) -> CGImage? {
        let semaphore = DispatchSemaphore(value: 0)
        var captured: CGImage?

        Task.detached { [weak self] in
            defer { semaphore.signal() }
            guard let self = self else { return }
            do {
                guard let display = try await self.getDisplay() else { return }
                let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
                let config = SCStreamConfiguration()
                config.sourceRect = rect
                config.width = max(1, outWidth)
                config.height = max(1, outHeight)
                config.scalesToFit = true
                config.showsCursor = false
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.colorSpaceName = CGColorSpace.sRGB
                captured = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            } catch {
                self.resetDisplayCache()
                captured = nil
            }
        }

        _ = semaphore.wait(timeout: .now() + 1.5)
        return captured
    }

    func sampleColorAt(point pt: CGPoint) -> (r: Int, g: Int, b: Int)? {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let rx = max(0.0, min(bounds.width - 5.0, pt.x - 2.0))
        let ry = max(0.0, min(bounds.height - 5.0, pt.y - 2.0))
        let rect = CGRect(x: rx, y: ry, width: 5, height: 5)
        guard let img = captureRectSRGB(rect, outWidth: 5, outHeight: 5),
              let provider = img.dataProvider,
              let cfData = provider.data,
              let ptr = CFDataGetBytePtr(cfData) else {
            return nil
        }
        let w = img.width
        let h = img.height
        let bpr = img.bytesPerRow
        let bpp = max(4, img.bitsPerPixel / 8)
        let len = CFDataGetLength(cfData)
        var sumR = 0, sumG = 0, sumB = 0, n = 0
        for y in 0..<h {
            for x in 0..<w {
                let idx = y * bpr + x * bpp
                if idx + 2 < len {
                    sumB += Int(ptr[idx])
                    sumG += Int(ptr[idx + 1])
                    sumR += Int(ptr[idx + 2])
                    n += 1
                }
            }
        }
        guard n > 0 else { return nil }
        return (sumR / n, sumG / n, sumB / n)
    }

    func scanForCreatureCluster(settings: TundraSettings, outX: inout Int, outY: inout Int, outPx: inout Int) -> Bool {
        outX = 0
        outY = 0
        outPx = 0

        let bounds = CGDisplayBounds(CGMainDisplayID())
        let minX = Int(bounds.width * 0.10)
        let maxX = Int(bounds.width * 0.90)
        let minY = Int(bounds.height * 0.16)
        let maxY = Int(bounds.height * 0.78)
        let scanW = max(1, maxX - minX)
        let scanH = max(1, maxY - minY)

        let rect = CGRect(x: Double(minX), y: Double(minY), width: Double(scanW), height: Double(scanH))
        guard let image = captureRectSRGB(rect, outWidth: scanW, outHeight: scanH),
              let provider = image.dataProvider,
              let cfData = provider.data,
              let ptr = CFDataGetBytePtr(cfData) else {
            return false
        }

        let width = image.width
        let height = image.height
        let bpr = image.bytesPerRow
        let bpp = max(4, image.bitsPerPixel / 8)
        let dataLen = CFDataGetLength(cfData)

        let cellSize = 32
        let cols = max(1, (width + cellSize - 1) / cellSize)
        let rows = max(1, (height + cellSize - 1) / cellSize)
        var cellCounts = [Int](repeating: 0, count: cols * rows)
        var cellSumX = [Int](repeating: 0, count: cols * rows)
        var cellSumY = [Int](repeating: 0, count: cols * rows)

        let mode = settings.scanMode
        let tol = settings.colorTol
        let tR = settings.customR
        let tG = settings.customG
        let tB = settings.customB

        var y = 0
        while y < height {
            let rowOffset = y * bpr
            let cy = y / cellSize
            var x = 0
            while x < width {
                let idx = rowOffset + x * bpp
                if idx + 2 < dataLen {
                    let b = Int(ptr[idx])
                    let g = Int(ptr[idx + 1])
                    let r = Int(ptr[idx + 2])

                    var match = false
                    if mode == 2 {
                        if abs(r - tR) <= tol && abs(g - tG) <= tol && abs(b - tB) <= tol {
                            match = true
                        }
                    } else if mode == 1 {
                        if r > 195 && g < 90 && b < 90 && (r - max(g, b)) > 105 {
                            match = true
                        }
                    } else {
                        if r > 195 && g < 85 && b < 85 && (r - max(g, b)) > 105 {
                            match = true
                        } else {
                            let maxC = max(r, max(g, b))
                            let minC = min(r, min(g, b))
                            let sat = maxC - minC
                            let isPaleSky = (r > 145 && g > 180 && b > 215)
                            if sat >= 90 && maxC >= 110 && !isPaleSky {
                                match = true
                            }
                        }
                    }

                    if match {
                        let cx = x / cellSize
                        let ci = cy * cols + cx
                        cellCounts[ci] += 1
                        cellSumX[ci] += x
                        cellSumY[ci] += y
                    }
                }
                x += 4
            }
            y += 4
        }

        var bestScore = 0
        var bestCx = -1
        var bestCy = -1
        for cy in 0..<rows {
            for cx in 0..<cols {
                var score = 0
                for dy in -1...1 {
                    let ny = cy + dy
                    if ny < 0 || ny >= rows { continue }
                    for dx in -1...1 {
                        let nx = cx + dx
                        if nx < 0 || nx >= cols { continue }
                        score += cellCounts[ny * cols + nx]
                    }
                }
                if score > bestScore {
                    bestScore = score
                    bestCx = cx
                    bestCy = cy
                }
            }
        }

        guard bestScore >= 8 && bestCx >= 0 else { return false }

        var totalX = 0
        var totalY = 0
        var totalPts = 0
        for dy in -1...1 {
            let ny = bestCy + dy
            if ny < 0 || ny >= rows { continue }
            for dx in -1...1 {
                let nx = bestCx + dx
                if nx < 0 || nx >= cols { continue }
                let ci = ny * cols + nx
                totalX += cellSumX[ci]
                totalY += cellSumY[ci]
                totalPts += cellCounts[ci]
            }
        }

        guard totalPts > 0 else { return false }
        outX = minX + (totalX / totalPts)
        outY = minY + (totalY / totalPts)
        outPx = totalPts
        return true
    }
}

@available(macOS 14.0, *)
final class TundraBatModule: NSObject, NSTextFieldDelegate {
    private enum ModuleMode {
        case idle
        case tundra
        case batSwitchOnly
    }

    private let logCallback: (String) -> Void
    private let isHostRunning: () -> Bool
    private let setHostButtonsEnabled: (Bool) -> Void
    private let scanner = TundraScreenScanner()

    // Palette
    private let bgInput = NSColor(calibratedRed: 0.192, green: 0.196, blue: 0.267, alpha: 1.0)
    private let fgText = NSColor(calibratedRed: 0.804, green: 0.839, blue: 0.957, alpha: 1.0)
    private let colGreen = NSColor(calibratedRed: 0.651, green: 0.890, blue: 0.631, alpha: 1.0)
    private let colYellow = NSColor(calibratedRed: 0.976, green: 0.886, blue: 0.686, alpha: 1.0)
    private let colRed = NSColor(calibratedRed: 0.953, green: 0.545, blue: 0.659, alpha: 1.0)
    private let colTeal = NSColor(calibratedRed: 0.580, green: 0.886, blue: 0.835, alpha: 1.0)
    private let colPeach = NSColor(calibratedRed: 0.980, green: 0.702, blue: 0.529, alpha: 1.0)
    private let colMauve = NSColor(calibratedRed: 0.796, green: 0.651, blue: 0.969, alpha: 1.0)

    // Isolated UI Controls (Tab 4 only)
    private var btnToggleTundra: NSButton!
    private var btnToggleBatSwitch: NSButton!
    private var lblTundraCount: NSTextField!
    private var lblTundraStatus: NSTextField!
    private var lblTundraRadar: NSTextField!
    private var chkTundraScan: NSButton!
    private var popTundraScanMode: NSPopUpButton!
    private var colorSwatch: NSView!
    private var lblPickedColor: NSTextField!
    private var txtTundraColorTol: NSTextField!
    private var chkTundraJump: NSButton!
    private var chkBatCycle: NSButton!
    private var txtBatSlots: NSTextField!
    private var chkBatOnlyAutoClick: NSButton!
    private var txtBatSwings: NSTextField!
    private var txtBatSwingMs: NSTextField!
    private var txtBatSwitchMs: NSTextField!
    private var chkTundraPatrol: NSButton!
    private var txtTundraIdleSec: NSTextField!
    private var txtTundraMoveMs: NSTextField!

    // Isolated State
    private let stateLock = NSLock()
    private var _activeMode: ModuleMode = .idle
    private var _runGeneration: UInt64 = 0
    private var workerThread: Thread?

    private let settingsLock = NSLock()
    private var cachedSettings = TundraSettings.defaults

    private var customColorR = 220
    private var customColorG = 55
    private var customColorB = 55
    private var tundraCycles = 0
    private var manualBatSwitches = 0

    // Isolated HID event source with zero post-warp suppression delay
    private static let sharedEventSource: CGEventSource? = {
        let src = CGEventSource(stateID: .hidSystemState)
        src?.localEventsSuppressionInterval = 0.0
        return src
    }()

    init(
        log: @escaping (String) -> Void,
        isHostRunning: @escaping () -> Bool,
        setHostButtonsEnabled: @escaping (Bool) -> Void
    ) {
        self.logCallback = log
        self.isHostRunning = isHostRunning
        self.setHostButtonsEnabled = setHostButtonsEnabled
        super.init()
    }

    var isRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _activeMode != .idle
    }

    // MARK: - Build Tab 4 UI (630 x 325 FlippedView)
    func buildTab(in v: NSView) {
        btnToggleTundra = makeButton("START TUNDRA (F9)", x: 14, y: 8, w: 175, h: 32, bg: colPeach, fg: .black, action: #selector(onToggleTundra))
        v.addSubview(btnToggleTundra)

        btnToggleBatSwitch = makeButton("BAT SWITCH ONLY (F10)", x: 198, y: 8, w: 185, h: 32, bg: colMauve, fg: .black, action: #selector(onToggleBatSwitch))
        v.addSubview(btnToggleBatSwitch)

        lblTundraCount = makeLabel("Cycles / Switches: 0", x: 394, y: 15, w: 220, size: 12, bold: true, color: colTeal)
        v.addSubview(lblTundraCount)

        lblTundraStatus = makeLabel("Tundra Status: IDLE (F9 = Tundra AFK | F10 = Bat Switch Only)", x: 14, y: 46, w: 600, size: 11.5, bold: true, color: colYellow)
        v.addSubview(lblTundraStatus)

        lblTundraRadar = makeLabel("Creature Radar: Ready", x: 14, y: 66, w: 600, size: 11.5, bold: true, color: colTeal)
        v.addSubview(lblTundraRadar)

        chkTundraScan = makeCheckbox("Enable Screen Scan to Steer & Walk Toward Creatures (F9 Tundra Mode)", checked: true, x: 14, y: 90, w: 560)
        v.addSubview(chkTundraScan)

        v.addSubview(makeLabel("Scan Mode:", x: 14, y: 120, w: 82))
        popTundraScanMode = NSPopUpButton(frame: NSRect(x: 98, y: 116, width: 205, height: 24), pullsDown: false)
        popTundraScanMode.addItems(withTitles: [
            "Auto (HP Red + Vibrant Mob)",
            "Health Bar Red Only",
            "Custom Color (Eyedropper)"
        ])
        popTundraScanMode.target = self
        popTundraScanMode.action = #selector(onSettingChanged)
        v.addSubview(popTundraScanMode)

        let btnPickColor = makeButton("Pick Color (3s)", x: 312, y: 116, w: 118, h: 25, bg: bgInput, fg: .white, action: #selector(onPickCreatureColor))
        v.addSubview(btnPickColor)

        colorSwatch = NSView(frame: NSRect(x: 438, y: 117, width: 22, height: 22))
        colorSwatch.wantsLayer = true
        colorSwatch.layer?.borderWidth = 1.0
        colorSwatch.layer?.borderColor = NSColor.white.cgColor
        v.addSubview(colorSwatch)

        lblPickedColor = makeLabel("(220,55,55)", x: 468, y: 120, w: 140)
        v.addSubview(lblPickedColor)

        v.addSubview(makeLabel("Tolerance:", x: 14, y: 151, w: 74))
        txtTundraColorTol = makeInput("40", x: 90, y: 147, w: 56)
        v.addSubview(txtTundraColorTol)

        let btnTestScan = makeButton("Test Creature Scan Now", x: 158, y: 146, w: 180, h: 26, bg: colTeal, fg: .black, action: #selector(onTestCreatureScan))
        v.addSubview(btnTestScan)

        chkTundraJump = makeCheckbox("Jump (Space) on idle patrol", checked: false, x: 350, y: 150, w: 260)
        v.addSubview(chkTundraJump)

        chkBatCycle = makeCheckbox("Switch Bat Slots on Swing:", checked: true, x: 14, y: 182, w: 196)
        v.addSubview(chkBatCycle)

        txtBatSlots = makeInput("1,3,4,5", x: 214, y: 179, w: 98)
        v.addSubview(txtBatSlots)

        chkBatOnlyAutoClick = makeCheckbox("Auto-Click in F10 (OFF = manual clicks)", checked: false, x: 322, y: 182, w: 290)
        v.addSubview(chkBatOnlyAutoClick)

        v.addSubview(makeLabel("Swings/Bat:", x: 14, y: 214, w: 82))
        txtBatSwings = makeInput("1", x: 98, y: 210, w: 52)
        v.addSubview(txtBatSwings)

        v.addSubview(makeLabel("Swing ms:", x: 162, y: 214, w: 70))
        txtBatSwingMs = makeInput("160", x: 234, y: 210, w: 62)
        v.addSubview(txtBatSwingMs)

        v.addSubview(makeLabel("Switch ms:", x: 308, y: 214, w: 72))
        txtBatSwitchMs = makeInput("85", x: 382, y: 210, w: 62)
        v.addSubview(txtBatSwitchMs)

        chkTundraPatrol = makeCheckbox("Move W/S if Idle For:", checked: true, x: 14, y: 244, w: 155)
        v.addSubview(chkTundraPatrol)

        txtTundraIdleSec = makeInput("30", x: 172, y: 241, w: 56)
        v.addSubview(txtTundraIdleSec)

        v.addSubview(makeLabel("sec", x: 234, y: 245, w: 32))
        v.addSubview(makeLabel("Move ms:", x: 270, y: 245, w: 65))
        txtTundraMoveMs = makeInput("450", x: 338, y: 241, w: 65)
        v.addSubview(txtTundraMoveMs)

        let note = NSTextField(wrappingLabelWithString: "TUNDRA (F9): Scans creatures, steers & walks, switches bats on swing, steps W/S if idle.\nBAT SWITCH (F10): Manual fight assist — every Left-Click swaps to your next bat slot (zero auto-walk).")
        note.frame = NSRect(x: 14, y: 273, width: 600, height: 44)
        note.textColor = colTeal
        note.font = NSFont.systemFont(ofSize: 11)
        v.addSubview(note)

        loadSettingsFromDefaults()
        updateCustomColorUI()
        syncSettingsFromUI(save: false)
    }

    // MARK: - Public Control API
    func setHostBusy(_ hostBusy: Bool) {
        DispatchQueue.main.async {
            guard !self.isRunning else { return }
            self.btnToggleTundra?.isEnabled = !hostBusy
            self.btnToggleBatSwitch?.isEnabled = !hostBusy
        }
    }

    func toggleTundra() {
        if isRunning {
            stop()
            return
        }
        if isHostRunning() {
            logCallback("Stop Fishing/Treadmill first before starting Tundra AFK (F9).")
            return
        }
        startMode(.tundra)
    }

    func toggleBatSwitch() {
        if isRunning {
            stop()
            return
        }
        if isHostRunning() {
            logCallback("Stop Fishing/Treadmill first before starting Bat Switch Only (F10).")
            return
        }
        startMode(.batSwitchOnly)
    }

    func stop() {
        stateLock.lock()
        guard _activeMode != .idle else {
            stateLock.unlock()
            return
        }
        _activeMode = .idle
        _runGeneration &+= 1
        stateLock.unlock()

        DispatchQueue.main.async {
            if let b = self.btnToggleTundra {
                self.setButtonStyle(b, title: "START TUNDRA (F9)", bg: self.colPeach, fg: .black)
                b.isEnabled = true
            }
            if let b = self.btnToggleBatSwitch {
                self.setButtonStyle(b, title: "BAT SWITCH ONLY (F10)", bg: self.colMauve, fg: .black)
                b.isEnabled = true
            }
            self.lblTundraStatus?.stringValue = "Tundra Status: STOPPED (F9 = Tundra AFK | F10 = Bat Switch Only)"
            self.lblTundraStatus?.textColor = self.colYellow
            self.lblTundraRadar?.stringValue = "Creature Radar: Ready"
            self.lblTundraRadar?.textColor = self.colTeal
        }
        setHostButtonsEnabled(true)
        logCallback("Tundra / Bat Switch STOPPED.")
        NSSound.beep()
    }

    func shutdown() {
        syncSettingsFromUI(save: true)
        stateLock.lock()
        _activeMode = .idle
        _runGeneration &+= 1
        stateLock.unlock()
    }

    private func startMode(_ mode: ModuleMode) {
        syncSettingsFromUI(save: true)
        stateLock.lock()
        guard _activeMode == .idle else {
            stateLock.unlock()
            return
        }
        _activeMode = mode
        _runGeneration &+= 1
        let runId = _runGeneration
        stateLock.unlock()

        setHostButtonsEnabled(false)
        DispatchQueue.main.async {
            if mode == .tundra {
                self.setButtonStyle(self.btnToggleTundra, title: "STOP TUNDRA (F9)", bg: self.colRed, fg: .black)
                self.btnToggleBatSwitch.isEnabled = false
                self.lblTundraCount.stringValue = "Tundra Cycles: \(self.tundraCycles)"
                self.lblTundraStatus.stringValue = "Tundra Status: RUNNING (Press F9 to Stop)"
                self.lblTundraStatus.textColor = self.colGreen
            } else {
                self.setButtonStyle(self.btnToggleBatSwitch, title: "STOP BAT SWITCH (F10)", bg: self.colRed, fg: .black)
                self.btnToggleTundra.isEnabled = false
                self.lblTundraCount.stringValue = "Bat Switches: \(self.manualBatSwitches)"
                self.lblTundraStatus.stringValue = "Tundra Status: BAT SWITCH ONLY ACTIVE (Press F10 to Stop)"
                self.lblTundraStatus.textColor = self.colMauve
            }
        }

        if mode == .tundra {
            logCallback("Tundra AFK (F9) STARTED! Auto-scanning & switching bats on swing...")
            let t = Thread { [weak self] in self?.tundraLoop(runId: runId) }
            workerThread = t
            t.start()
        } else {
            logCallback("Bat Switch Only (F10) STARTED! Left-Click in Roblox to auto-cycle bats.")
            let t = Thread { [weak self] in self?.batSwitchOnlyLoop(runId: runId) }
            workerThread = t
            t.start()
        }
        NSSound.beep()
    }

    // MARK: - Actions
    @objc private func onToggleTundra() { toggleTundra() }
    @objc private func onToggleBatSwitch() { toggleBatSwitch() }
    @objc private func onSettingChanged() { syncSettingsFromUI(save: true) }

    func controlTextDidChange(_ obj: Notification) { syncSettingsFromUI(save: true) }
    func controlTextDidEndEditing(_ obj: Notification) { syncSettingsFromUI(save: true) }

    @objc private func onPickCreatureColor() {
        logCallback("Hover mouse directly over a Tundra creature in Roblox! Sampling color in 3 seconds...")
        Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false) { [weak self] _ in
            guard let self = self else { return }
            let pt = CGEvent(source: nil)?.location ?? .zero
            guard let rgb = self.scanner.sampleColorAt(point: pt) else {
                self.logCallback("Color sample failed! Verify Screen Recording permission.")
                return
            }
            self.customColorR = rgb.r
            self.customColorG = rgb.g
            self.customColorB = rgb.b
            self.updateCustomColorUI()
            self.popTundraScanMode.selectItem(at: 2)
            self.syncSettingsFromUI(save: true)
            NSSound.beep()
            self.logCallback("Picked Creature Color at (\(Int(pt.x)),\(Int(pt.y))): RGB(\(rgb.r), \(rgb.g), \(rgb.b)) [Mode -> Custom Color]")
        }
    }

    @objc private func onTestCreatureScan() {
        syncSettingsFromUI(save: true)
        let s = currentSettings()
        let modeName = popTundraScanMode.titleOfSelectedItem ?? "Auto"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            var tx = 0, ty = 0, px = 0
            let found = self.scanner.scanForCreatureCluster(settings: s, outX: &tx, outY: &ty, outPx: &px)
            let msg = found
                ? "Creature Cluster FOUND!\nMode: \(modeName)\nCenter: X=\(tx), Y=\(ty)\nCluster Density: \(px) px"
                : "No creature cluster detected right now.\nMode: \(modeName)\nTip: Use 'Pick Color (3s)' directly on a monster if Auto mode ignores its colors."
            self.logCallback(msg.replacingOccurrences(of: "\n", with: " | "))
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Creature Scan Test"
                alert.informativeText = msg
                alert.alertStyle = found ? .informational : .warning
                alert.runModal()
            }
        }
    }

    // MARK: - Isolated Settings Persistence (tundra_* keys only)
    private func readSettingsFromUI() -> TundraSettings {
        let d = TundraSettings.defaults
        let slots = txtBatSlots.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return TundraSettings(
            scanEnabled: chkTundraScan.state == .on,
            scanMode: max(0, min(2, popTundraScanMode.indexOfSelectedItem)),
            customR: max(0, min(255, customColorR)),
            customG: max(0, min(255, customColorG)),
            customB: max(0, min(255, customColorB)),
            colorTol: Self.parseInt(txtTundraColorTol.stringValue, fallback: d.colorTol, min: 10, max: 120),
            batCycleEnabled: chkBatCycle.state == .on,
            batSlots: slots.isEmpty ? d.batSlots : slots,
            batSwingsPerSlot: Self.parseInt(txtBatSwings.stringValue, fallback: d.batSwingsPerSlot, min: 1, max: 20),
            batSwingDelayMs: Self.parseInt(txtBatSwingMs.stringValue, fallback: d.batSwingDelayMs, min: 50, max: 2000),
            batSwitchDelayMs: Self.parseInt(txtBatSwitchMs.stringValue, fallback: d.batSwitchDelayMs, min: 35, max: 1000),
            batOnlyAutoClick: chkBatOnlyAutoClick.state == .on,
            patrolEnabled: chkTundraPatrol.state == .on,
            idleSec: Self.parseInt(txtTundraIdleSec.stringValue, fallback: d.idleSec, min: 5, max: 180),
            moveHoldMs: Self.parseInt(txtTundraMoveMs.stringValue, fallback: d.moveHoldMs, min: 100, max: 2500),
            jumpEnabled: chkTundraJump.state == .on
        )
    }

    private func currentSettings() -> TundraSettings {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        return cachedSettings
    }

    private func syncSettingsFromUI(save: Bool) {
        let snap = readSettingsFromUI()
        settingsLock.lock()
        cachedSettings = snap
        settingsLock.unlock()
        if save {
            let ud = UserDefaults.standard
            ud.set(snap.scanEnabled, forKey: "tundra_scanEnabled")
            ud.set(snap.scanMode, forKey: "tundra_scanMode")
            ud.set(snap.customR, forKey: "tundra_customR")
            ud.set(snap.customG, forKey: "tundra_customG")
            ud.set(snap.customB, forKey: "tundra_customB")
            ud.set(snap.colorTol, forKey: "tundra_colorTol")
            ud.set(snap.batCycleEnabled, forKey: "tundra_batCycleEnabled")
            ud.set(snap.batSlots, forKey: "tundra_batSlots")
            ud.set(snap.batSwingsPerSlot, forKey: "tundra_batSwings")
            ud.set(snap.batSwingDelayMs, forKey: "tundra_batSwingMs")
            ud.set(snap.batSwitchDelayMs, forKey: "tundra_batSwitchMs")
            ud.set(snap.batOnlyAutoClick, forKey: "tundra_batOnlyAutoClick")
            ud.set(snap.patrolEnabled, forKey: "tundra_patrolEnabled")
            ud.set(snap.idleSec, forKey: "tundra_idleSec")
            ud.set(snap.moveHoldMs, forKey: "tundra_moveHoldMs")
            ud.set(snap.jumpEnabled, forKey: "tundra_jumpEnabled")
        }
    }

    private func loadSettingsFromDefaults() {
        let ud = UserDefaults.standard
        if ud.object(forKey: "tundra_scanEnabled") != nil {
            chkTundraScan.state = ud.bool(forKey: "tundra_scanEnabled") ? .on : .off
        }
        if ud.object(forKey: "tundra_scanMode") != nil {
            let m = max(0, min(2, ud.integer(forKey: "tundra_scanMode")))
            popTundraScanMode.selectItem(at: m)
        }
        if ud.object(forKey: "tundra_customR") != nil { customColorR = max(0, min(255, ud.integer(forKey: "tundra_customR"))) }
        if ud.object(forKey: "tundra_customG") != nil { customColorG = max(0, min(255, ud.integer(forKey: "tundra_customG"))) }
        if ud.object(forKey: "tundra_customB") != nil { customColorB = max(0, min(255, ud.integer(forKey: "tundra_customB"))) }
        if ud.object(forKey: "tundra_colorTol") != nil {
            txtTundraColorTol.stringValue = "\(max(10, min(120, ud.integer(forKey: "tundra_colorTol"))))"
        }
        if ud.object(forKey: "tundra_batCycleEnabled") != nil {
            chkBatCycle.state = ud.bool(forKey: "tundra_batCycleEnabled") ? .on : .off
        }
        if let slots = ud.string(forKey: "tundra_batSlots"), !slots.isEmpty {
            txtBatSlots.stringValue = slots
        }
        if ud.object(forKey: "tundra_batSwings") != nil {
            txtBatSwings.stringValue = "\(max(1, min(20, ud.integer(forKey: "tundra_batSwings"))))"
        }
        if ud.object(forKey: "tundra_batSwingMs") != nil {
            txtBatSwingMs.stringValue = "\(max(50, min(2000, ud.integer(forKey: "tundra_batSwingMs"))))"
        }
        if ud.object(forKey: "tundra_batSwitchMs") != nil {
            txtBatSwitchMs.stringValue = "\(max(35, min(1000, ud.integer(forKey: "tundra_batSwitchMs"))))"
        }
        if ud.object(forKey: "tundra_batOnlyAutoClick") != nil {
            chkBatOnlyAutoClick.state = ud.bool(forKey: "tundra_batOnlyAutoClick") ? .on : .off
        }
        if ud.object(forKey: "tundra_patrolEnabled") != nil {
            chkTundraPatrol.state = ud.bool(forKey: "tundra_patrolEnabled") ? .on : .off
        }
        if ud.object(forKey: "tundra_idleSec") != nil {
            txtTundraIdleSec.stringValue = "\(max(5, min(180, ud.integer(forKey: "tundra_idleSec"))))"
        }
        if ud.object(forKey: "tundra_moveHoldMs") != nil {
            txtTundraMoveMs.stringValue = "\(max(100, min(2500, ud.integer(forKey: "tundra_moveHoldMs"))))"
        }
        if ud.object(forKey: "tundra_jumpEnabled") != nil {
            chkTundraJump.state = ud.bool(forKey: "tundra_jumpEnabled") ? .on : .off
        }
    }

    private func updateCustomColorUI() {
        let r = CGFloat(max(0, min(255, customColorR))) / 255.0
        let g = CGFloat(max(0, min(255, customColorG))) / 255.0
        let b = CGFloat(max(0, min(255, customColorB))) / 255.0
        colorSwatch.layer?.backgroundColor = NSColor(calibratedRed: r, green: g, blue: b, alpha: 1.0).cgColor
        lblPickedColor.stringValue = "(\(customColorR),\(customColorG),\(customColorB))"
    }

    // MARK: - Tundra & Bat Switch Loops
    private func batSwitchOnlyLoop(runId: UInt64) {
        var batIndex = 0
        var wasLeftDown = false
        var lastSwitchTime = Date.distantPast

        while isActiveRun(runId) {
            let settings = currentSettings()
            let batKeys = parseBatKeys(settings.batSlots)
            if batKeys.isEmpty {
                _ = sleepInterruptibly(0.1, runId: runId)
                continue
            }

            var ourAppActive = false
            DispatchQueue.main.sync {
                ourAppActive = NSApp.isActive
            }

            if settings.batOnlyAutoClick {
                if !ourAppActive {
                    let pt = CGEvent(source: nil)?.location ?? .zero
                    Self.postLeftMouse(down: true, at: pt)
                    Thread.sleep(forTimeInterval: 0.022)
                    Self.postLeftMouse(down: false, at: pt)

                    let swDelay = Double(settings.batSwitchDelayMs) / 1000.0
                    guard sleepInterruptibly(swDelay, runId: runId) else { break }

                    let keyToEquip = batKeys[batIndex % batKeys.count]
                    batIndex = (batIndex + 1) % batKeys.count
                    Self.pressKey(keyToEquip, holdMs: 35)
                    manualBatSwitches += 1
                    let snapshot = manualBatSwitches
                    DispatchQueue.main.async { self.lblTundraCount.stringValue = "Bat Switches: \(snapshot)" }

                    let swingGap = max(0.04, Double(settings.batSwingDelayMs - settings.batSwitchDelayMs) / 1000.0)
                    guard sleepInterruptibly(swingGap, runId: runId) else { break }
                } else {
                    guard sleepInterruptibly(0.08, runId: runId) else { break }
                }
            } else {
                let isLeftDown = !ourAppActive && CGEventSource.buttonState(.combinedSessionState, button: .left)
                let now = Date()
                let newClickEdge = isLeftDown && !wasLeftDown
                let repeatThreshold = Double(max(120, settings.batSwingDelayMs + settings.batSwitchDelayMs)) / 1000.0
                let heldRepeat = isLeftDown && now.timeIntervalSince(lastSwitchTime) >= repeatThreshold

                wasLeftDown = isLeftDown

                if newClickEdge || heldRepeat {
                    let waitSwap = max(0.035, Double(settings.batSwitchDelayMs + Int.random(in: -10...12)) / 1000.0)
                    guard sleepInterruptibly(waitSwap, runId: runId) else { break }

                    let nextBatKey = batKeys[batIndex % batKeys.count]
                    batIndex = (batIndex + 1) % batKeys.count
                    Self.pressKey(nextBatKey, holdMs: 35)
                    lastSwitchTime = Date()
                    manualBatSwitches += 1
                    let snapshot = manualBatSwitches
                    DispatchQueue.main.async { self.lblTundraCount.stringValue = "Bat Switches: \(snapshot)" }
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    private func tundraLoop(runId: UInt64) {
        guard sleepInterruptibly(1.5, runId: runId) else { return }

        var batIndex = 0
        var nextForward = true
        var lastActiveTime = Date()
        var lastSearchPan = Date()

        while isActiveRun(runId) {
            let settings = currentSettings()
            let batKeys = parseBatKeys(settings.batSlots)

            if settings.scanEnabled {
                var tx = 0, ty = 0, px = 0
                let found = scanner.scanForCreatureCluster(settings: settings, outX: &tx, outY: &ty, outPx: &px)
                let idleLeft = max(0, settings.idleSec - Int(Date().timeIntervalSince(lastActiveTime)))

                DispatchQueue.main.async {
                    if found {
                        self.lblTundraRadar.stringValue = "Creature Radar: LOCKED at (\(tx),\(ty)) [\(px) px]"
                        self.lblTundraRadar.textColor = self.colGreen
                    } else {
                        self.lblTundraRadar.stringValue = "Creature Radar: Scanning... (Idle step in \(idleLeft)s)"
                        self.lblTundraRadar.textColor = self.colTeal
                    }
                }

                if found {
                    lastActiveTime = Date()
                    let bounds = CGDisplayBounds(CGMainDisplayID())
                    let centerX = Int(bounds.midX)
                    let dx = tx - centerX
                    setTundraStatus("Tundra Status: Moving to Creature (dx=\(dx), \(px)px)", color: colGreen)

                    if abs(dx) > 75 {
                        let steerPx = max(-95, min(95, Int(Double(dx) * 0.28)))
                        steerCameraHorizontal(totalDeltaPx: steerPx, runId: runId)
                        guard isActiveRun(runId) else { break }
                    }

                    if px < 65 || ty < Int(bounds.height * 0.42) {
                        holdKeyInterruptibly(UInt16(kVK_ANSI_W), seconds: 0.32, runId: runId)
                        guard isActiveRun(runId) else { break }
                    }

                    executeBatCycle(settings: settings, runId: runId, batKeys: batKeys, batIndex: &batIndex)
                } else {
                    let idleElapsed = Date().timeIntervalSince(lastActiveTime)
                    if settings.patrolEnabled && idleElapsed >= Double(settings.idleSec) {
                        performIdleForwardBackStep(settings: settings, runId: runId, nextForward: &nextForward)
                        lastActiveTime = Date()
                        lastSearchPan = Date()
                        guard isActiveRun(runId) else { break }
                        executeBatCycle(settings: settings, runId: runId, batKeys: batKeys, batIndex: &batIndex)
                    } else {
                        if Date().timeIntervalSince(lastSearchPan) >= 6.0 {
                            steerCameraHorizontal(totalDeltaPx: 65, runId: runId)
                            lastSearchPan = Date()
                        }
                        guard sleepInterruptibly(0.18, runId: runId) else { break }
                    }
                }
            } else {
                let left = max(0, settings.idleSec - Int(Date().timeIntervalSince(lastActiveTime)))
                setTundraStatus("Tundra Status: Bat Switch Active (Idle step in \(left)s)", color: colTeal)
                DispatchQueue.main.async {
                    self.lblTundraRadar.stringValue = "Creature Radar: OFF (Continuous Bat Switch + Idle Move)"
                    self.lblTundraRadar.textColor = self.fgText
                }

                executeBatCycle(settings: settings, runId: runId, batKeys: batKeys, batIndex: &batIndex)
                guard isActiveRun(runId) else { break }

                if settings.patrolEnabled && Date().timeIntervalSince(lastActiveTime) >= Double(settings.idleSec) {
                    performIdleForwardBackStep(settings: settings, runId: runId, nextForward: &nextForward)
                    lastActiveTime = Date()
                }
            }
        }
    }

    private func executeBatCycle(settings: TundraSettings, runId: UInt64, batKeys: [CGKeyCode], batIndex: inout Int) {
        let bounds = CGDisplayBounds(CGMainDisplayID())
        let clickPt = CGPoint(x: bounds.midX, y: bounds.height * 0.48)
        let swings = max(1, settings.batSwingsPerSlot)

        for _ in 0..<swings {
            guard isActiveRun(runId) else { return }
            Self.moveCursorSafely(to: clickPt)
            Thread.sleep(forTimeInterval: 0.015)
            Self.postLeftMouse(down: true, at: clickPt)
            Thread.sleep(forTimeInterval: 0.022)
            Self.postLeftMouse(down: false, at: clickPt)

            let swingDelay = max(0.045, Double(settings.batSwingDelayMs + Int.random(in: -15...20)) / 1000.0)
            guard sleepInterruptibly(swingDelay, runId: runId) else { return }
        }

        if settings.batCycleEnabled && !batKeys.isEmpty {
            let keyToEquip = batKeys[batIndex % batKeys.count]
            batIndex = (batIndex + 1) % batKeys.count
            Self.pressKey(keyToEquip, holdMs: 40)

            let swDelay = max(0.035, Double(settings.batSwitchDelayMs + Int.random(in: -10...15)) / 1000.0)
            guard sleepInterruptibly(swDelay, runId: runId) else { return }
        }

        tundraCycles += 1
        let snapshot = tundraCycles
        DispatchQueue.main.async { self.lblTundraCount.stringValue = "Tundra Cycles: \(snapshot)" }
    }

    private func performIdleForwardBackStep(settings: TundraSettings, runId: UInt64, nextForward: inout Bool) {
        let moveKey = UInt16(nextForward ? kVK_ANSI_W : kVK_ANSI_S)
        let dirName = nextForward ? "FORWARD (W)" : "BACKWARD (S)"
        nextForward.toggle()

        let holdMs = max(100, settings.moveHoldMs + Int.random(in: -50...70))
        logCallback("Tundra idle (\(settings.idleSec)s) -> stepping \(dirName) for \(holdMs)ms...")
        setTundraStatus("Tundra Status: Patrol Step \(dirName)...", color: colYellow)

        holdKeyInterruptibly(moveKey, seconds: Double(holdMs) / 1000.0, runId: runId)
        guard isActiveRun(runId) else { return }

        if settings.jumpEnabled {
            Self.pressKey(UInt16(kVK_Space), holdMs: 55)
            guard sleepInterruptibly(0.15, runId: runId) else { return }
        }

        if settings.scanEnabled {
            steerCameraHorizontal(totalDeltaPx: Bool.random() ? 95 : -95, runId: runId)
        }
    }

    private func steerCameraHorizontal(totalDeltaPx: Int, runId: UInt64) {
        guard totalDeltaPx != 0 && isActiveRun(runId) else { return }
        let bounds = CGDisplayBounds(CGMainDisplayID())
        var curPt = CGPoint(x: bounds.midX, y: bounds.height * 0.42)
        Self.moveCursorSafely(to: curPt)
        guard sleepInterruptibly(0.03, runId: runId) else { return }

        Self.postRightMouse(type: .rightMouseDown, at: curPt, dx: 0, dy: 0)
        defer {
            Self.postRightMouse(type: .rightMouseUp, at: curPt, dx: 0, dy: 0)
        }
        guard sleepInterruptibly(0.03, runId: runId) else { return }

        let steps = 6
        let stepDx = totalDeltaPx / steps
        let remDx = totalDeltaPx - (stepDx * steps)
        for i in 0..<steps {
            guard isActiveRun(runId) else { break }
            let d = stepDx + (i == 0 ? remDx : 0)
            if d != 0 {
                curPt.x += CGFloat(d)
                Self.postRightMouse(type: .rightMouseDragged, at: curPt, dx: Int64(d), dy: 0)
            }
            if !sleepInterruptibly(0.014, runId: runId) { break }
        }
        Thread.sleep(forTimeInterval: 0.025)
    }

    // MARK: - Isolated CGEvent & Utility Helpers
    private static func moveCursorSafely(to pt: CGPoint) {
        CGWarpMouseCursorPosition(pt)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        CGEvent(mouseEventSource: sharedEventSource, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?
            .post(tap: .cgSessionEventTap)
    }

    private static func postLeftMouse(down: Bool, at pt: CGPoint) {
        let type: CGEventType = down ? .leftMouseDown : .leftMouseUp
        CGEvent(mouseEventSource: sharedEventSource, mouseType: type, mouseCursorPosition: pt, mouseButton: .left)?
            .post(tap: .cgSessionEventTap)
    }

    private static func postRightMouse(type: CGEventType, at pt: CGPoint, dx: Int64, dy: Int64) {
        let ev = CGEvent(mouseEventSource: sharedEventSource, mouseType: type, mouseCursorPosition: pt, mouseButton: .right)
        ev?.setIntegerValueField(.mouseEventDeltaX, value: dx)
        ev?.setIntegerValueField(.mouseEventDeltaY, value: dy)
        ev?.post(tap: .cgSessionEventTap)
    }

    private static func pressKey(_ vk: CGKeyCode, holdMs: Int) {
        CGEvent(keyboardEventSource: sharedEventSource, virtualKey: vk, keyDown: true)?.post(tap: .cgSessionEventTap)
        Thread.sleep(forTimeInterval: Double(holdMs) / 1000.0)
        CGEvent(keyboardEventSource: sharedEventSource, virtualKey: vk, keyDown: false)?.post(tap: .cgSessionEventTap)
    }

    private func holdKeyInterruptibly(_ vk: CGKeyCode, seconds: Double, runId: UInt64) {
        guard isActiveRun(runId) else { return }
        CGEvent(keyboardEventSource: Self.sharedEventSource, virtualKey: vk, keyDown: true)?.post(tap: .cgSessionEventTap)
        defer {
            CGEvent(keyboardEventSource: Self.sharedEventSource, virtualKey: vk, keyDown: false)?.post(tap: .cgSessionEventTap)
        }
        _ = sleepInterruptibly(seconds, runId: runId)
    }

    private func parseBatKeys(_ text: String) -> [CGKeyCode] {
        let seps = CharacterSet(charactersIn: ", ;-|")
        let tokens = text.components(separatedBy: seps).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var keys: [CGKeyCode] = []
        let map: [Character: Int] = [
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "A": kVK_ANSI_A, "B": kVK_ANSI_B, "C": kVK_ANSI_C, "D": kVK_ANSI_D, "E": kVK_ANSI_E,
            "F": kVK_ANSI_F, "G": kVK_ANSI_G, "H": kVK_ANSI_H, "I": kVK_ANSI_I, "J": kVK_ANSI_J,
            "K": kVK_ANSI_K, "L": kVK_ANSI_L, "M": kVK_ANSI_M, "N": kVK_ANSI_N, "O": kVK_ANSI_O,
            "P": kVK_ANSI_P, "Q": kVK_ANSI_Q, "R": kVK_ANSI_R, "S": kVK_ANSI_S, "T": kVK_ANSI_T,
            "U": kVK_ANSI_U, "V": kVK_ANSI_V, "W": kVK_ANSI_W, "X": kVK_ANSI_X, "Y": kVK_ANSI_Y,
            "Z": kVK_ANSI_Z
        ]
        for tok in tokens {
            if let ch = tok.trimmingCharacters(in: .whitespaces).uppercased().first, let code = map[ch] {
                keys.append(UInt16(code))
            }
        }
        return keys
    }

    private func isActiveRun(_ runId: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _activeMode != .idle && _runGeneration == runId
    }

    private func sleepInterruptibly(_ seconds: Double, runId: UInt64) -> Bool {
        if seconds <= 0 { return isActiveRun(runId) }
        let deadline = Date().addingTimeInterval(seconds)
        while isActiveRun(runId) {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { return true }
            Thread.sleep(forTimeInterval: Swift.min(0.04, remaining))
        }
        return false
    }

    private func setTundraStatus(_ text: String, color: NSColor) {
        DispatchQueue.main.async {
            self.lblTundraStatus?.stringValue = text
            self.lblTundraStatus?.textColor = color
        }
    }

    private func setButtonStyle(_ button: NSButton, title: String, bg: NSColor, fg: NSColor) {
        button.title = title
        button.wantsLayer = true
        button.layer?.backgroundColor = bg.cgColor
        button.layer?.cornerRadius = 5
        button.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .foregroundColor: fg,
                .font: NSFont.boldSystemFont(ofSize: 11.5)
            ]
        )
    }

    private func makeLabel(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat = 11.5, bold: Bool = false, color: NSColor? = nil) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: x, y: y, width: w, height: 18)
        lbl.textColor = color ?? fgText
        lbl.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        return lbl
    }

    private func makeInput(_ value: String, x: CGFloat, y: CGFloat, w: CGFloat) -> NSTextField {
        let tf = NSTextField(string: value)
        tf.frame = NSRect(x: x, y: y, width: w, height: 22)
        tf.backgroundColor = bgInput
        tf.textColor = .white
        tf.drawsBackground = true
        tf.isBordered = true
        tf.delegate = self
        return tf
    }

    private func makeCheckbox(_ title: String, checked: Bool, x: CGFloat, y: CGFloat, w: CGFloat) -> NSButton {
        let btn = NSButton(checkboxWithTitle: title, target: self, action: #selector(onSettingChanged))
        btn.frame = NSRect(x: x, y: y, width: w, height: 20)
        btn.state = checked ? .on : .off
        btn.attributedTitle = NSAttributedString(
            string: title,
            attributes: [
                .foregroundColor: fgText,
                .font: NSFont.systemFont(ofSize: 11.5)
            ]
        )
        return btn
    }

    private func makeButton(_ title: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, bg: NSColor, fg: NSColor, action: Selector) -> NSButton {
        let btn = NSButton(frame: NSRect(x: x, y: y, width: w, height: h))
        btn.isBordered = false
        btn.target = self
        btn.action = action
        setButtonStyle(btn, title: title, bg: bg, fg: fg)
        return btn
    }

    private static func parseInt(_ text: String, fallback: Int, min minVal: Int, max maxVal: Int) -> Int {
        guard let v = Int(text.trimmingCharacters(in: .whitespaces)) else { return fallback }
        return Swift.max(minVal, Swift.min(maxVal, v))
    }
}
