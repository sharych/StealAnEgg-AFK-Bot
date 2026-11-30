import Cocoa
import Carbon
import ScreenCaptureKit
import ApplicationServices

// MARK: - Top-Down Flipped Container View
final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - Snapshot Settings Struct
struct BotSettings {
    var timeoutSec: Double
    var maxClicks: Int
    var clickSpeedMs: Int
    var postCatchWaitSec: Double
    var castX: Double
    var castY: Double
    var castHoldSec: Double
    var enable2xGlitch: Bool
    var rodKey: String
    var swapKey: String
    var randomize: Bool
    var enableAntiAfk: Bool
    var camMinSec: Int
    var camMaxSec: Int
    var camDragPx: Int
    var camArrowAssist: Bool

    // Tundra & Bat Switch Settings
    var tundraScanEnabled: Bool
    var tundraScanMode: Int // 0 = Auto (HP Red + Vibrant), 1 = HP Red Only, 2 = Custom Color
    var tundraCustomR: Int
    var tundraCustomG: Int
    var tundraCustomB: Int
    var tundraColorTol: Int
    var batCycleEnabled: Bool
    var batSlots: String
    var batSwingsPerSlot: Int
    var batSwingDelayMs: Int
    var batSwitchDelayMs: Int
    var batOnlyAutoClick: Bool
    var tundraPatrolEnabled: Bool
    var tundraIdleSec: Int
    var tundraMoveHoldMs: Int
    var tundraJumpEnabled: Bool

    static let defaults = BotSettings(
        timeoutSec: 9.0,
        maxClicks: 48,
        clickSpeedMs: 30,
        postCatchWaitSec: 2.5,
        castX: 1138.0,
        castY: 362.0,
        castHoldSec: 1.10,
        enable2xGlitch: true,
        rodKey: "9",
        swapKey: "3",
        randomize: true,
        enableAntiAfk: true,
        camMinSec: 45,
        camMaxSec: 110,
        camDragPx: 120,
        camArrowAssist: true,
        tundraScanEnabled: true,
        tundraScanMode: 0,
        tundraCustomR: 220,
        tundraCustomG: 55,
        tundraCustomB: 55,
        tundraColorTol: 40,
        batCycleEnabled: true,
        batSlots: "1,3,4,5",
        batSwingsPerSlot: 1,
        batSwingDelayMs: 160,
        batSwitchDelayMs: 85,
        batOnlyAutoClick: false,
        tundraPatrolEnabled: true,
        tundraIdleSec: 30,
        tundraMoveHoldMs: 450,
        tundraJumpEnabled: false
    )
}

// MARK: - ScreenCaptureKit Radars (macOS 14+, Forced sRGB for Display P3 Macs)
@available(macOS 14.0, *)
final class ScreenScanner {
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

    func scanForStopButton(outRedCount: inout Int, outThreshold: inout Int) -> Bool {
        outRedCount = 0
        outThreshold = 40

        let bounds = CGDisplayBounds(CGMainDisplayID())
        let w = Double(bounds.width)
        let h = Double(bounds.height)
        let minX = w * 0.65
        let maxX = w * 0.85
        let minY = h * 0.80
        let maxY = h * 0.95

        let scanW = max(1, Int(maxX - minX))
        let scanH = max(1, Int(maxY - minY))
        let sampledPixels = max(1, ((scanW + 2) / 3) * ((scanH + 2) / 3))
        outThreshold = min(50, max(18, Int((Double(sampledPixels) * (40.0 / 6912.0)).rounded())))

        let rect = CGRect(x: minX, y: minY, width: Double(scanW), height: Double(scanH))
        guard let image = captureRectSRGB(rect, outWidth: scanW, outHeight: scanH),
              let provider = image.dataProvider,
              let cfData = provider.data,
              let ptr = CFDataGetBytePtr(cfData) else {
            return false
        }

        let width = image.width
        let height = image.height
        let bytesPerRow = image.bytesPerRow
        let bytesPerPixel = max(4, image.bitsPerPixel / 8)
        let dataLen = CFDataGetLength(cfData)

        var redCount = 0
        var y = 0
        while y < height {
            let rowOffset = y * bytesPerRow
            var x = 0
            while x < width {
                let idx = rowOffset + x * bytesPerPixel
                if idx + 2 < dataLen {
                    let b = Int(ptr[idx])
                    let g = Int(ptr[idx + 1])
                    let r = Int(ptr[idx + 2])
                    if r > 220 && g > 85 && g < 145 && b > 75 && b < 140 {
                        redCount += 1
                    }
                }
                x += 3
            }
            y += 3
        }
        outRedCount = redCount
        return redCount >= outThreshold
    }

    func scanForStopButton(outRedCount: inout Int) -> Bool {
        var threshold = 40
        return scanForStopButton(outRedCount: &outRedCount, outThreshold: &threshold)
    }

    func scanForCreatureCluster(settings: BotSettings, outX: inout Int, outY: inout Int, outPx: inout Int) -> Bool {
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

        let mode = settings.tundraScanMode
        let tol = settings.tundraColorTol
        let tR = settings.tundraCustomR
        let tG = settings.tundraCustomG
        let tB = settings.tundraCustomB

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

// MARK: - Global Carbon Hotkey Callback Bridge
private weak var sharedAppController: BotAppController?

private func carbonHotKeyHandler(
    nextHandler: EventHandlerCallRef?,
    event: EventRef?,
    userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event = event else { return noErr }
    var hkID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hkID
    )
    if status == noErr {
        DispatchQueue.main.async {
            switch hkID.id {
            case 1: sharedAppController?.toggleFishingBot()
            case 2: sharedAppController?.doTurboClickTest()
            case 3: sharedAppController?.toggleTreadmillBot()
            case 4: sharedAppController?.toggleTundraBot()
            case 5: sharedAppController?.toggleBatSwitchBot()
            default: break
            }
        }
    }
    return noErr
}

// MARK: - Main Application Controller
@available(macOS 14.0, *)
final class BotAppController: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
    private enum BotMode {
        case idle
        case fishing
        case treadmill
        case tundra
        case batSwitchOnly
    }

    // Shared HID event source with zero post-warp suppression delay
    private static let sharedEventSource: CGEventSource? = {
        let src = CGEventSource(stateID: .hidSystemState)
        src?.localEventsSuppressionInterval = 0.0
        return src
    }()

    private var window: NSWindow!
    private let radar = ScreenScanner()

    // Header UI
    private var lblStatus: NSTextField!
    private var btnToggleFishing: NSButton!
    private var btnToggleTreadmill: NSButton!
    private var btnToggleTundra: NSButton!
    private var btnToggleBatSwitch: NSButton!
    private var lblFishCount: NSTextField!
    private var lblElapsedTime: NSTextField!
    private var lblRadar: NSTextField!
    private var txtLog: NSTextView!

    // Tab 1 Controls
    private var txtTimeout: NSTextField!
    private var txtMaxClicks: NSTextField!
    private var txtClickSpeedMs: NSTextField!
    private var txtPostCatchWait: NSTextField!

    // Tab 2 Controls
    private var txtCastX: NSTextField!
    private var txtCastY: NSTextField!
    private var txtCastHold: NSTextField!
    private var chk2xGlitch: NSButton!
    private var txtRodKey: NSTextField!
    private var txtSwapKey: NSTextField!

    // Tab 3 Controls
    private var chkRandomize: NSButton!
    private var chkAntiAfk: NSButton!
    private var txtCamMinSec: NSTextField!
    private var txtCamMaxSec: NSTextField!
    private var txtCamDragPx: NSTextField!
    private var chkCamArrowAssist: NSButton!

    // Tab 4 Controls (Tundra & Bat Switch)
    private var chkTundraScan: NSButton!
    private var popScanMode: NSPopUpButton!
    private var swatchView: NSView!
    private var lblPickedColor: NSTextField!
    private var txtColorTol: NSTextField!
    private var chkBatCycle: NSButton!
    private var txtBatSlots: NSTextField!
    private var chkBatOnlyAutoClick: NSButton!
    private var txtBatSwings: NSTextField!
    private var txtBatSwingMs: NSTextField!
    private var txtBatSwitchMs: NSTextField!
    private var chkTundraPatrol: NSButton!
    private var txtTundraIdleSec: NSTextField!
    private var txtTundraMoveMs: NSTextField!
    private var chkTundraJump: NSButton!

    private var customColorR = 220
    private var customColorG = 55
    private var customColorB = 55

    // State
    private let stateLock = NSLock()
    private var _isRunning = false
    private var _runGeneration: UInt64 = 0
    private var _activeMode: BotMode = .idle
    private var _isTestClicking = false

    private var isRunning: Bool {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _isRunning }
    }

    private var activeMode: BotMode {
        get { stateLock.lock(); defer { stateLock.unlock() }; return _activeMode }
    }

    private let settingsLock = NSLock()
    private var cachedSettings = BotSettings.defaults

    private let radarQueue = DispatchQueue(label: "com.stealanegg.radar", qos: .userInteractive)
    private let radarBusyLock = NSLock()
    private var isRadarTimerBusy = false
    private var lastRadarUiUpdate = Date.distantPast

    private let logDateFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm:ss"
        return df
    }()

    private var startTime = Date()
    private var fishCaught = 0
    private var camRotationsDone = 0
    private var tundraCycles = 0
    private var manualBatSwitches = 0
    private var workerThread: Thread?
    private var uiTimer: Timer?
    private var radarTimer: Timer?
    private var hotKeyRefs: [EventHotKeyRef?] = []

    // Palette
    private let bgMain = NSColor(calibratedRed: 0.118, green: 0.118, blue: 0.180, alpha: 1.0)
    private let bgHeader = NSColor(calibratedRed: 0.094, green: 0.094, blue: 0.145, alpha: 1.0)
    private let bgInput = NSColor(calibratedRed: 0.192, green: 0.196, blue: 0.267, alpha: 1.0)
    private let fgText = NSColor(calibratedRed: 0.804, green: 0.839, blue: 0.957, alpha: 1.0)
    private let colGreen = NSColor(calibratedRed: 0.651, green: 0.890, blue: 0.631, alpha: 1.0)
    private let colBlue = NSColor(calibratedRed: 0.537, green: 0.706, blue: 0.980, alpha: 1.0)
    private let colCyan = NSColor(calibratedRed: 0.537, green: 0.863, blue: 0.922, alpha: 1.0)
    private let colPurple = NSColor(calibratedRed: 0.796, green: 0.651, blue: 0.969, alpha: 1.0)
    private let colYellow = NSColor(calibratedRed: 0.976, green: 0.886, blue: 0.686, alpha: 1.0)
    private let colRed = NSColor(calibratedRed: 0.953, green: 0.545, blue: 0.659, alpha: 1.0)
    private let colTeal = NSColor(calibratedRed: 0.580, green: 0.886, blue: 0.835, alpha: 1.0)

    func applicationDidFinishLaunching(_ notification: Notification) {
        sharedAppController = self
        setupMenu()
        buildUI()
        loadSettingsFromDefaults()
        syncSettingsFromUI(save: false)
        registerGlobalHotkeys()
        startTimers()
        checkPermissionsOnLaunch()
        log("Bot v6.0 (macOS) ready! F6=Fishing | F8=Treadmill | F9=Tundra | F10=Bat Switch Only.")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func windowWillClose(_ notification: Notification) {
        syncSettingsFromUI(save: true)
        stateLock.lock()
        _isRunning = false
        _activeMode = .idle
        _runGeneration &+= 1
        stateLock.unlock()

        uiTimer?.invalidate()
        radarTimer?.invalidate()
        for ref in hotKeyRefs {
            if let r = ref { UnregisterEventHotKey(r) }
        }
    }

    private func setupMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu()
        appMenu.addItem(NSMenuItem(title: "Quit StealAnEgg AFK Bot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    private func checkPermissionsOnLaunch() {
        if !AXIsProcessTrusted() {
            log("⚠️ Accessibility permission not yet granted! Enable StealAnEgg_AFK_Bot in System Settings -> Privacy & Security -> Accessibility (if updated, remove and re-add the app).")
        }
        if !CGPreflightScreenCaptureAccess() {
            log("⚠️ Screen Recording permission not yet granted! Enable StealAnEgg_AFK_Bot in System Settings -> Privacy & Security -> Screen Recording.")
            CGRequestScreenCaptureAccess()
        }
    }

    // MARK: - Build UI
    private func buildUI() {
        let winWidth: CGFloat = 720
        let winHeight: CGFloat = 765
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: winWidth, height: winHeight),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Steal an Egg - Smart AFK Bot (macOS v6.0)"
        window.center()
        window.delegate = self

        let root = FlippedView(frame: NSRect(x: 0, y: 0, width: winWidth, height: winHeight))
        root.wantsLayer = true
        root.layer?.backgroundColor = bgMain.cgColor
        window.contentView = root

        // Header Panel
        let header = FlippedView(frame: NSRect(x: 0, y: 0, width: winWidth, height: 135))
        header.wantsLayer = true
        header.layer?.backgroundColor = bgHeader.cgColor
        root.addSubview(header)

        lblStatus = makeLabel("STATUS: IDLE (F6=Fish | F8=Treadmill | F9=Tundra | F10=Bat Switch)", x: 20, y: 12, w: 680, size: 12.5, bold: true, color: colYellow)
        header.addSubview(lblStatus)

        btnToggleFishing = makeButton("FISHING (F6)", x: 20, y: 44, w: 122, h: 44, bg: colGreen, fg: .black, action: #selector(onToggleFishingClick))
        header.addSubview(btnToggleFishing)

        btnToggleTreadmill = makeButton("TREADMILL (F8)", x: 149, y: 44, w: 132, h: 44, bg: colBlue, fg: .black, action: #selector(onToggleTreadmillClick))
        header.addSubview(btnToggleTreadmill)

        btnToggleTundra = makeButton("TUNDRA (F9)", x: 288, y: 44, w: 122, h: 44, bg: colCyan, fg: .black, action: #selector(onToggleTundraClick))
        header.addSubview(btnToggleTundra)

        btnToggleBatSwitch = makeButton("BAT SWITCH (F10)", x: 417, y: 44, w: 140, h: 44, bg: colPurple, fg: .black, action: #selector(onToggleBatSwitchClick))
        header.addSubview(btnToggleBatSwitch)

        lblFishCount = makeLabel("Fish Caught: 0", x: 568, y: 46, w: 140, size: 12, bold: true, color: colTeal)
        header.addSubview(lblFishCount)

        lblElapsedTime = makeLabel("Elapsed: 00:00:00", x: 568, y: 72, w: 140, size: 11, bold: false, color: fgText)
        header.addSubview(lblElapsedTime)

        lblRadar = makeLabel("Radar Status: Ready (Waiting for STOP button)", x: 20, y: 102, w: 680, size: 11.5, bold: true, color: colTeal)
        header.addSubview(lblRadar)

        // Tab View
        let tabView = NSTabView(frame: NSRect(x: 15, y: 145, width: 690, height: 370))
        root.addSubview(tabView)

        let tab1 = NSTabViewItem(identifier: "tab1")
        tab1.label = "1. Fishing Radar"
        let v1 = FlippedView(frame: NSRect(x: 0, y: 0, width: 670, height: 330))
        v1.wantsLayer = true
        v1.layer?.backgroundColor = bgMain.cgColor
        tab1.view = v1
        buildTab1(in: v1)
        tabView.addTabViewItem(tab1)

        let tab2 = NSTabViewItem(identifier: "tab2")
        tab2.label = "2. Casting"
        let v2 = FlippedView(frame: NSRect(x: 0, y: 0, width: 670, height: 330))
        v2.wantsLayer = true
        v2.layer?.backgroundColor = bgMain.cgColor
        tab2.view = v2
        buildTab2(in: v2)
        tabView.addTabViewItem(tab2)

        let tab3 = NSTabViewItem(identifier: "tab3")
        tab3.label = "3. Treadmill Anti-AFK"
        let v3 = FlippedView(frame: NSRect(x: 0, y: 0, width: 670, height: 330))
        v3.wantsLayer = true
        v3.layer?.backgroundColor = bgMain.cgColor
        tab3.view = v3
        buildTab3(in: v3)
        tabView.addTabViewItem(tab3)

        let tab4 = NSTabViewItem(identifier: "tab4")
        tab4.label = "4. Tundra & Bat Switch"
        let v4 = FlippedView(frame: NSRect(x: 0, y: 0, width: 670, height: 330))
        v4.wantsLayer = true
        v4.layer?.backgroundColor = bgMain.cgColor
        tab4.view = v4
        buildTab4(in: v4)
        tabView.addTabViewItem(tab4)

        // Activity Log
        root.addSubview(makeLabel("Activity Log:", x: 18, y: 524, w: 200, size: 12, bold: true, color: fgText))
        root.addSubview(makeButton("Clear Log", x: 615, y: 520, w: 90, h: 24, bg: bgInput, fg: .white, action: #selector(onClearLog)))

        let scroll = NSScrollView(frame: NSRect(x: 15, y: 550, width: 690, height: 195))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        txtLog = NSTextView(frame: NSRect(x: 0, y: 0, width: 675, height: 195))
        txtLog.isEditable = false
        txtLog.backgroundColor = NSColor(calibratedRed: 0.067, green: 0.067, blue: 0.106, alpha: 1.0)
        txtLog.textColor = colGreen
        txtLog.font = NSFont(name: "Menlo", size: 11) ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        txtLog.autoresizingMask = [.width]
        scroll.documentView = txtLog
        root.addSubview(scroll)

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func buildTab1(in v: NSView) {
        var y: CGFloat = 20
        v.addSubview(makeLabel("Bite Timeout (Max wait in water before recasting):", x: 20, y: y + 4, w: 310))
        txtTimeout = makeInput("9.00", x: 340, y: y, w: 75)
        v.addSubview(txtTimeout)
        v.addSubview(makeLabel("seconds (Default: 9.00s)", x: 425, y: y + 4, w: 195))

        y += 40
        v.addSubview(makeLabel("Max Click Safety Cap (Stops instantly when caught):", x: 20, y: y + 4, w: 310))
        txtMaxClicks = makeInput("48", x: 340, y: y, w: 75)
        v.addSubview(txtMaxClicks)
        v.addSubview(makeLabel("max clicks", x: 425, y: y + 4, w: 150))

        y += 40
        v.addSubview(makeLabel("Click Speed (ms delay between taps):", x: 20, y: y + 4, w: 310))
        txtClickSpeedMs = makeInput("30", x: 340, y: y, w: 75)
        v.addSubview(txtClickSpeedMs)
        v.addSubview(makeLabel("ms (Default: 30ms)", x: 425, y: y + 4, w: 160))

        y += 40
        v.addSubview(makeLabel("Post-Catch Wait (Wait for reward popup to clear):", x: 20, y: y + 4, w: 310))
        txtPostCatchWait = makeInput("2.50", x: 340, y: y, w: 75)
        v.addSubview(txtPostCatchWait)
        v.addSubview(makeLabel("seconds", x: 425, y: y + 4, w: 150))

        y += 46
        v.addSubview(makeButton("Instant Test 20 Clicks (F7)", x: 20, y: y, w: 250, h: 34, bg: colYellow, fg: .black, action: #selector(onTestClicks)))
        v.addSubview(makeButton("Test Radar Scan Right Now", x: 290, y: y, w: 240, h: 34, bg: colBlue, fg: .black, action: #selector(onTestRadar)))

        y += 48
        let note = makeLabel(
            "macOS v6.0 Fixes: Zero-suppression cursor warp, session-tap clicks, and forced sRGB capture.\n" +
            "Use 'Pick Point' on Tab 2 once to match your Mac's Roblox window water coordinates.",
            x: 20, y: y, w: 630, size: 11.5, bold: false, color: colGreen
        )
        note.maximumNumberOfLines = 3
        note.frame.size.height = 55
        v.addSubview(note)
    }

    private func buildTab2(in v: NSView) {
        var y: CGFloat = 20
        v.addSubview(makeLabel("Cast Aim Coordinates (Water target in display points):", x: 20, y: y, w: 400))
        y += 26
        v.addSubview(makeLabel("X:", x: 20, y: y + 4, w: 20))
        txtCastX = makeInput("1138", x: 45, y: y, w: 75)
        v.addSubview(txtCastX)

        v.addSubview(makeLabel("Y:", x: 140, y: y + 4, w: 20))
        txtCastY = makeInput("362", x: 165, y: y, w: 75)
        v.addSubview(txtCastY)

        v.addSubview(makeButton("Pick Point (3s Countdown)", x: 265, y: y - 1, w: 190, h: 28, bg: bgInput, fg: .white, action: #selector(onPickPoint)))

        y += 42
        v.addSubview(makeLabel("Cast Hold Duration (1.10s = PERFECT! Charge):", x: 20, y: y + 4, w: 310))
        txtCastHold = makeInput("1.10", x: 340, y: y, w: 75)
        v.addSubview(txtCastHold)

        y += 40
        chk2xGlitch = makeCheckbox("Enable Hotbar Key Swap Glitch (Default ON: Keys 9 & 3)", checked: true, x: 20, y: y, w: 560)
        v.addSubview(chk2xGlitch)

        y += 36
        v.addSubview(makeLabel("Rod Hotbar Key:", x: 20, y: y + 4, w: 115))
        txtRodKey = makeInput("9", x: 140, y: y, w: 45)
        v.addSubview(txtRodKey)

        v.addSubview(makeLabel("Swap Item Key:", x: 215, y: y + 4, w: 110))
        txtSwapKey = makeInput("3", x: 330, y: y, w: 45)
        v.addSubview(txtSwapKey)
    }

    private func buildTab3(in v: NSView) {
        var y: CGFloat = 18
        chkRandomize = makeCheckbox("Humanize Timings (+/- random variance to avoid pattern detection)", checked: true, x: 20, y: y, w: 580)
        v.addSubview(chkRandomize)

        y += 30
        chkAntiAfk = makeCheckbox("Enable Smooth Right-Click Camera Rotate Anti-AFK (Never presses WASD!)", checked: true, x: 20, y: y, w: 590)
        v.addSubview(chkAntiAfk)

        y += 38
        v.addSubview(makeLabel("Random Camera Rotate Interval (Min / Max Sec):", x: 20, y: y + 4, w: 300))
        txtCamMinSec = makeInput("45", x: 330, y: y, w: 65)
        v.addSubview(txtCamMinSec)
        v.addSubview(makeLabel("to", x: 405, y: y + 4, w: 20))
        txtCamMaxSec = makeInput("110", x: 430, y: y, w: 65)
        v.addSubview(txtCamMaxSec)
        v.addSubview(makeLabel("sec (1-2m)", x: 505, y: y + 4, w: 90))

        y += 38
        v.addSubview(makeLabel("Camera Right-Click Drag Distance (Points):", x: 20, y: y + 4, w: 300))
        txtCamDragPx = makeInput("120", x: 330, y: y, w: 65)
        v.addSubview(txtCamDragPx)
        v.addSubview(makeLabel("pt (Swings & returns)", x: 405, y: y + 4, w: 180))

        y += 34
        chkCamArrowAssist = makeCheckbox("Also gently tap Left/Right Arrow keys (< / >) during rotation", checked: true, x: 20, y: y, w: 560)
        v.addSubview(chkCamArrowAssist)

        y += 36
        v.addSubview(makeButton("Test Smooth Camera Rotate (2s Delay)", x: 20, y: y, w: 290, h: 34, bg: colBlue, fg: .black, action: #selector(onTestCamRotate)))

        y += 46
        let note = makeLabel(
            "How to use Treadmill Speed AFK (F8):\n" +
            "Stand on your treadmill in Roblox so your character is running, then press F8.\n" +
            "Every random 45-110s, the bot smoothly rotates the camera and returns without touching WASD.",
            x: 20, y: y, w: 620, size: 11.5, bold: false, color: colTeal
        )
        note.maximumNumberOfLines = 4
        note.frame.size.height = 65
        v.addSubview(note)
    }

    private func buildTab4(in v: NSView) {
        var y: CGFloat = 14
        chkTundraScan = makeCheckbox("Enable Screen Scan to Find, Steer & Walk Toward Creatures (F9 Tundra Mode)", checked: true, x: 20, y: y, w: 610)
        v.addSubview(chkTundraScan)

        y += 30
        v.addSubview(makeLabel("Scan Mode:", x: 20, y: y + 4, w: 80))
        popScanMode = NSPopUpButton(frame: NSRect(x: 105, y: y, width: 225, height: 24), pullsDown: false)
        popScanMode.addItems(withTitles: [
            "Auto (HP Red + Vibrant Mob)",
            "Health Bar Red Only",
            "Custom Color (Eyedropper)"
        ])
        popScanMode.target = self
        popScanMode.action = #selector(onSettingChanged)
        v.addSubview(popScanMode)

        v.addSubview(makeButton("Pick Color (3s)", x: 340, y: y - 1, w: 122, h: 26, bg: bgInput, fg: .white, action: #selector(onPickCreatureColor)))

        swatchView = NSView(frame: NSRect(x: 470, y: y, width: 24, height: 24))
        swatchView.wantsLayer = true
        swatchView.layer?.borderWidth = 1
        swatchView.layer?.borderColor = NSColor.gray.cgColor
        swatchView.layer?.backgroundColor = NSColor(calibratedRed: CGFloat(customColorR) / 255.0, green: CGFloat(customColorG) / 255.0, blue: CGFloat(customColorB) / 255.0, alpha: 1.0).cgColor
        v.addSubview(swatchView)

        lblPickedColor = makeLabel("(\(customColorR),\(customColorG),\(customColorB))", x: 500, y: y + 4, w: 140)
        v.addSubview(lblPickedColor)

        y += 34
        v.addSubview(makeLabel("Color Tolerance:", x: 20, y: y + 4, w: 110))
        txtColorTol = makeInput("40", x: 135, y: y, w: 65)
        v.addSubview(txtColorTol)
        v.addSubview(makeButton("Test Creature Scan Now", x: 220, y: y - 1, w: 205, h: 26, bg: colCyan, fg: .black, action: #selector(onTestCreatureScan)))

        y += 34
        chkBatCycle = makeCheckbox("Switch Bat Slots on Swing:", checked: true, x: 20, y: y + 1, w: 185)
        v.addSubview(chkBatCycle)
        txtBatSlots = makeInput("1,3,4,5", x: 210, y: y, w: 120)
        v.addSubview(txtBatSlots)
        chkBatOnlyAutoClick = makeCheckbox("Auto-Click in F10 Mode (OFF = on your clicks)", checked: false, x: 340, y: y + 1, w: 320)
        v.addSubview(chkBatOnlyAutoClick)

        y += 34
        v.addSubview(makeLabel("Swings / Bat:", x: 20, y: y + 4, w: 85))
        txtBatSwings = makeInput("1", x: 110, y: y, w: 55)
        v.addSubview(txtBatSwings)
        v.addSubview(makeLabel("Swing ms:", x: 185, y: y + 4, w: 68))
        txtBatSwingMs = makeInput("160", x: 258, y: y, w: 65)
        v.addSubview(txtBatSwingMs)
        v.addSubview(makeLabel("Switch ms:", x: 345, y: y + 4, w: 72))
        txtBatSwitchMs = makeInput("85", x: 422, y: y, w: 65)
        v.addSubview(txtBatSwitchMs)

        y += 34
        chkTundraPatrol = makeCheckbox("Move Forward/Back (W/S) if Idle For:", checked: true, x: 20, y: y + 1, w: 255)
        v.addSubview(chkTundraPatrol)
        txtTundraIdleSec = makeInput("30", x: 280, y: y, w: 55)
        v.addSubview(txtTundraIdleSec)
        v.addSubview(makeLabel("sec   Move ms:", x: 342, y: y + 4, w: 98))
        txtTundraMoveMs = makeInput("450", x: 445, y: y, w: 65)
        v.addSubview(txtTundraMoveMs)

        y += 30
        chkTundraJump = makeCheckbox("Occasional Jump (Space) during 30s idle patrol", checked: false, x: 20, y: y, w: 420)
        v.addSubview(chkTundraJump)

        y += 28
        let note = makeLabel(
            "TUNDRA (F9): Scans creatures, steers & walks toward them, switches bats (1,3,4,5...) on each swing, and steps W/S if idle 30s.\n" +
            "BAT SWITCH (F10): Manual fight assist! Move & Left-Click freely in Roblox — every click auto-switches to your next bat!",
            x: 20, y: y, w: 635, size: 11, bold: false, color: colTeal
        )
        note.maximumNumberOfLines = 3
        note.frame.size.height = 48
        v.addSubview(note)
    }

    // MARK: - UI Helpers
    private func makeLabel(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat, size: CGFloat = 12, bold: Bool = false, color: NSColor? = nil) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.frame = NSRect(x: x, y: y, width: w, height: 22)
        lbl.font = bold ? NSFont.boldSystemFont(ofSize: size) : NSFont.systemFont(ofSize: size)
        lbl.textColor = color ?? fgText
        return lbl
    }

    private func makeInput(_ text: String, x: CGFloat, y: CGFloat, w: CGFloat) -> NSTextField {
        let tf = NSTextField(string: text)
        tf.frame = NSRect(x: x, y: y, width: w, height: 24)
        tf.backgroundColor = bgInput
        tf.textColor = .white
        tf.isBezeled = true
        tf.font = NSFont.systemFont(ofSize: 12)
        tf.delegate = self
        return tf
    }

    private func makeButton(_ title: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, bg: NSColor, fg: NSColor, action: Selector) -> NSButton {
        let btn = NSButton(frame: NSRect(x: x, y: y, width: w, height: h))
        btn.title = title
        btn.bezelStyle = .rounded
        btn.isBordered = false
        btn.wantsLayer = true
        btn.layer?.backgroundColor = bg.cgColor
        btn.layer?.cornerRadius = 5
        btn.font = NSFont.boldSystemFont(ofSize: 11.5)
        btn.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.foregroundColor: fg, .font: NSFont.boldSystemFont(ofSize: 11.5)]
        )
        btn.target = self
        btn.action = action
        return btn
    }

    private func setButtonStyle(_ btn: NSButton, title: String, bg: NSColor, fg: NSColor) {
        btn.layer?.backgroundColor = bg.cgColor
        btn.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.foregroundColor: fg, .font: NSFont.boldSystemFont(ofSize: 11.5)]
        )
    }

    private func makeCheckbox(_ title: String, checked: Bool, x: CGFloat, y: CGFloat, w: CGFloat) -> NSButton {
        let chk = NSButton(checkboxWithTitle: title, target: self, action: #selector(onSettingChanged))
        chk.frame = NSRect(x: x, y: y, width: w, height: 22)
        chk.state = checked ? .on : .off
        chk.attributedTitle = NSAttributedString(
            string: title,
            attributes: [.foregroundColor: fgText, .font: NSFont.systemFont(ofSize: 12)]
        )
        return chk
    }

    private func updateCustomColorUI() {
        swatchView.layer?.backgroundColor = NSColor(
            calibratedRed: CGFloat(customColorR) / 255.0,
            green: CGFloat(customColorG) / 255.0,
            blue: CGFloat(customColorB) / 255.0,
            alpha: 1.0
        ).cgColor
        lblPickedColor.stringValue = "(\(customColorR),\(customColorG),\(customColorB))"
    }

    // MARK: - Settings Reading & Persistence
    private static func parseDouble(_ text: String, fallback: Double, min minVal: Double, max maxVal: Double) -> Double {
        let normalized = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(normalized), v.isFinite else { return fallback }
        return Swift.min(maxVal, Swift.max(minVal, v))
    }

    private static func parseInt(_ text: String, fallback: Int, min minVal: Int, max maxVal: Int) -> Int {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = Int(trimmed) else { return fallback }
        return Swift.min(maxVal, Swift.max(minVal, v))
    }

    private func readSettingsFromUI() -> BotSettings {
        let d = BotSettings.defaults
        return BotSettings(
            timeoutSec: Self.parseDouble(txtTimeout.stringValue, fallback: d.timeoutSec, min: 1.0, max: 60.0),
            maxClicks: Self.parseInt(txtMaxClicks.stringValue, fallback: d.maxClicks, min: 1, max: 200),
            clickSpeedMs: Self.parseInt(txtClickSpeedMs.stringValue, fallback: d.clickSpeedMs, min: 5, max: 500),
            postCatchWaitSec: Self.parseDouble(txtPostCatchWait.stringValue, fallback: d.postCatchWaitSec, min: 0.5, max: 15.0),
            castX: Self.parseDouble(txtCastX.stringValue, fallback: d.castX, min: 0.0, max: 10000.0),
            castY: Self.parseDouble(txtCastY.stringValue, fallback: d.castY, min: 0.0, max: 10000.0),
            castHoldSec: Self.parseDouble(txtCastHold.stringValue, fallback: d.castHoldSec, min: 0.2, max: 5.0),
            enable2xGlitch: chk2xGlitch.state == .on,
            rodKey: txtRodKey.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? d.rodKey : txtRodKey.stringValue,
            swapKey: txtSwapKey.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? d.swapKey : txtSwapKey.stringValue,
            randomize: chkRandomize.state == .on,
            enableAntiAfk: chkAntiAfk.state == .on,
            camMinSec: Self.parseInt(txtCamMinSec.stringValue, fallback: d.camMinSec, min: 10, max: 600),
            camMaxSec: Self.parseInt(txtCamMaxSec.stringValue, fallback: d.camMaxSec, min: 15, max: 900),
            camDragPx: Self.parseInt(txtCamDragPx.stringValue, fallback: d.camDragPx, min: 30, max: 400),
            camArrowAssist: chkCamArrowAssist.state == .on,
            tundraScanEnabled: chkTundraScan.state == .on,
            tundraScanMode: max(0, popScanMode.indexOfSelectedItem),
            tundraCustomR: customColorR,
            tundraCustomG: customColorG,
            tundraCustomB: customColorB,
            tundraColorTol: Self.parseInt(txtColorTol.stringValue, fallback: d.tundraColorTol, min: 10, max: 120),
            batCycleEnabled: chkBatCycle.state == .on,
            batSlots: txtBatSlots.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
            batSwingsPerSlot: Self.parseInt(txtBatSwings.stringValue, fallback: d.batSwingsPerSlot, min: 1, max: 20),
            batSwingDelayMs: Self.parseInt(txtBatSwingMs.stringValue, fallback: d.batSwingDelayMs, min: 50, max: 2000),
            batSwitchDelayMs: Self.parseInt(txtBatSwitchMs.stringValue, fallback: d.batSwitchDelayMs, min: 35, max: 1000),
            batOnlyAutoClick: chkBatOnlyAutoClick.state == .on,
            tundraPatrolEnabled: chkTundraPatrol.state == .on,
            tundraIdleSec: Self.parseInt(txtTundraIdleSec.stringValue, fallback: d.tundraIdleSec, min: 5, max: 180),
            tundraMoveHoldMs: Self.parseInt(txtTundraMoveMs.stringValue, fallback: d.tundraMoveHoldMs, min: 100, max: 2500),
            tundraJumpEnabled: chkTundraJump.state == .on
        )
    }

    private func currentSettings() -> BotSettings {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        return cachedSettings
    }

    private func syncSettingsFromUI(save: Bool) {
        let s = readSettingsFromUI()
        settingsLock.lock()
        cachedSettings = s
        settingsLock.unlock()
        if save {
            saveSettingsToDefaults(s)
        }
    }

    private func saveSettingsToDefaults(_ s: BotSettings) {
        let ud = UserDefaults.standard
        ud.set(s.timeoutSec, forKey: "timeoutSec")
        ud.set(s.maxClicks, forKey: "maxClicks")
        ud.set(s.clickSpeedMs, forKey: "clickSpeedMs")
        ud.set(s.postCatchWaitSec, forKey: "postCatchWaitSec")
        ud.set(s.castX, forKey: "castX")
        ud.set(s.castY, forKey: "castY")
        ud.set(s.castHoldSec, forKey: "castHoldSec")
        ud.set(s.enable2xGlitch, forKey: "enable2xGlitch")
        ud.set(s.rodKey, forKey: "rodKey")
        ud.set(s.swapKey, forKey: "swapKey")
        ud.set(s.randomize, forKey: "randomize")
        ud.set(s.enableAntiAfk, forKey: "enableAntiAfk")
        ud.set(s.camMinSec, forKey: "camMinSec")
        ud.set(s.camMaxSec, forKey: "camMaxSec")
        ud.set(s.camDragPx, forKey: "camDragPx")
        ud.set(s.camArrowAssist, forKey: "camArrowAssist")

        ud.set(s.tundraScanEnabled, forKey: "tundraScanEnabled")
        ud.set(s.tundraScanMode, forKey: "tundraScanMode")
        ud.set(s.tundraCustomR, forKey: "tundraCustomR")
        ud.set(s.tundraCustomG, forKey: "tundraCustomG")
        ud.set(s.tundraCustomB, forKey: "tundraCustomB")
        ud.set(s.tundraColorTol, forKey: "tundraColorTol")
        ud.set(s.batCycleEnabled, forKey: "batCycleEnabled")
        ud.set(s.batSlots, forKey: "batSlots")
        ud.set(s.batSwingsPerSlot, forKey: "batSwingsPerSlot")
        ud.set(s.batSwingDelayMs, forKey: "batSwingDelayMs")
        ud.set(s.batSwitchDelayMs, forKey: "batSwitchDelayMs")
        ud.set(s.batOnlyAutoClick, forKey: "batOnlyAutoClick")
        ud.set(s.tundraPatrolEnabled, forKey: "tundraPatrolEnabled")
        ud.set(s.tundraIdleSec, forKey: "tundraIdleSec")
        ud.set(s.tundraMoveHoldMs, forKey: "tundraMoveHoldMs")
        ud.set(s.tundraJumpEnabled, forKey: "tundraJumpEnabled")
    }

    private func loadSettingsFromDefaults() {
        let ud = UserDefaults.standard
        if ud.object(forKey: "timeoutSec") != nil {
            txtTimeout.stringValue = String(format: "%.2f", Swift.min(60.0, Swift.max(1.0, ud.double(forKey: "timeoutSec"))))
        }
        if ud.object(forKey: "maxClicks") != nil {
            txtMaxClicks.stringValue = "\(Swift.min(200, Swift.max(1, ud.integer(forKey: "maxClicks"))))"
        }
        if ud.object(forKey: "clickSpeedMs") != nil {
            txtClickSpeedMs.stringValue = "\(Swift.min(500, Swift.max(5, ud.integer(forKey: "clickSpeedMs"))))"
        }
        if ud.object(forKey: "postCatchWaitSec") != nil {
            txtPostCatchWait.stringValue = String(format: "%.2f", Swift.min(15.0, Swift.max(0.5, ud.double(forKey: "postCatchWaitSec"))))
        }
        if ud.object(forKey: "castX") != nil {
            txtCastX.stringValue = "\(Int(Swift.max(0.0, ud.double(forKey: "castX"))))"
        }
        if ud.object(forKey: "castY") != nil {
            txtCastY.stringValue = "\(Int(Swift.max(0.0, ud.double(forKey: "castY"))))"
        }
        if ud.object(forKey: "castHoldSec") != nil {
            txtCastHold.stringValue = String(format: "%.2f", Swift.min(5.0, Swift.max(0.2, ud.double(forKey: "castHoldSec"))))
        }
        if ud.object(forKey: "enable2xGlitch") != nil {
            chk2xGlitch.state = ud.bool(forKey: "enable2xGlitch") ? .on : .off
        }
        if let rk = ud.string(forKey: "rodKey"), !rk.isEmpty { txtRodKey.stringValue = rk }
        if let sk = ud.string(forKey: "swapKey"), !sk.isEmpty { txtSwapKey.stringValue = sk }
        if ud.object(forKey: "randomize") != nil {
            chkRandomize.state = ud.bool(forKey: "randomize") ? .on : .off
        }
        if ud.object(forKey: "enableAntiAfk") != nil {
            chkAntiAfk.state = ud.bool(forKey: "enableAntiAfk") ? .on : .off
        }
        if ud.object(forKey: "camMinSec") != nil {
            txtCamMinSec.stringValue = "\(Swift.min(600, Swift.max(10, ud.integer(forKey: "camMinSec"))))"
        }
        if ud.object(forKey: "camMaxSec") != nil {
            txtCamMaxSec.stringValue = "\(Swift.min(900, Swift.max(15, ud.integer(forKey: "camMaxSec"))))"
        }
        if ud.object(forKey: "camDragPx") != nil {
            txtCamDragPx.stringValue = "\(Swift.min(400, Swift.max(30, ud.integer(forKey: "camDragPx"))))"
        }
        if ud.object(forKey: "camArrowAssist") != nil {
            chkCamArrowAssist.state = ud.bool(forKey: "camArrowAssist") ? .on : .off
        }

        if ud.object(forKey: "tundraScanEnabled") != nil {
            chkTundraScan.state = ud.bool(forKey: "tundraScanEnabled") ? .on : .off
        }
        if ud.object(forKey: "tundraScanMode") != nil {
            let idx = ud.integer(forKey: "tundraScanMode")
            if idx >= 0 && idx < popScanMode.numberOfItems { popScanMode.selectItem(at: idx) }
        }
        if ud.object(forKey: "tundraCustomR") != nil { customColorR = Swift.min(255, Swift.max(0, ud.integer(forKey: "tundraCustomR"))) }
        if ud.object(forKey: "tundraCustomG") != nil { customColorG = Swift.min(255, Swift.max(0, ud.integer(forKey: "tundraCustomG"))) }
        if ud.object(forKey: "tundraCustomB") != nil { customColorB = Swift.min(255, Swift.max(0, ud.integer(forKey: "tundraCustomB"))) }
        updateCustomColorUI()
        if ud.object(forKey: "tundraColorTol") != nil {
            txtColorTol.stringValue = "\(Swift.min(120, Swift.max(10, ud.integer(forKey: "tundraColorTol"))))"
        }
        if ud.object(forKey: "batCycleEnabled") != nil {
            chkBatCycle.state = ud.bool(forKey: "batCycleEnabled") ? .on : .off
        }
        if let bs = ud.string(forKey: "batSlots") { txtBatSlots.stringValue = bs }
        if ud.object(forKey: "batOnlyAutoClick") != nil {
            chkBatOnlyAutoClick.state = ud.bool(forKey: "batOnlyAutoClick") ? .on : .off
        }
        if ud.object(forKey: "batSwingsPerSlot") != nil {
            txtBatSwings.stringValue = "\(Swift.min(20, Swift.max(1, ud.integer(forKey: "batSwingsPerSlot"))))"
        }
        if ud.object(forKey: "batSwingDelayMs") != nil {
            txtBatSwingMs.stringValue = "\(Swift.min(2000, Swift.max(50, ud.integer(forKey: "batSwingDelayMs"))))"
        }
        if ud.object(forKey: "batSwitchDelayMs") != nil {
            txtBatSwitchMs.stringValue = "\(Swift.min(1000, Swift.max(35, ud.integer(forKey: "batSwitchDelayMs"))))"
        }
        if ud.object(forKey: "tundraPatrolEnabled") != nil {
            chkTundraPatrol.state = ud.bool(forKey: "tundraPatrolEnabled") ? .on : .off
        }
        if ud.object(forKey: "tundraIdleSec") != nil {
            txtTundraIdleSec.stringValue = "\(Swift.min(180, Swift.max(5, ud.integer(forKey: "tundraIdleSec"))))"
        }
        if ud.object(forKey: "tundraMoveHoldMs") != nil {
            txtTundraMoveMs.stringValue = "\(Swift.min(2500, Swift.max(100, ud.integer(forKey: "tundraMoveHoldMs"))))"
        }
        if ud.object(forKey: "tundraJumpEnabled") != nil {
            chkTundraJump.state = ud.bool(forKey: "tundraJumpEnabled") ? .on : .off
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        syncSettingsFromUI(save: true)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        syncSettingsFromUI(save: true)
    }

    @objc private func onSettingChanged() {
        syncSettingsFromUI(save: true)
    }

    // MARK: - Actions & Hotkeys
    private func registerGlobalHotkeys() {
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handlerStatus = InstallEventHandler(GetApplicationEventTarget(), carbonHotKeyHandler, 1, &eventSpec, nil, nil)
        if handlerStatus != noErr {
            log("⚠️ Failed to install global hotkey handler (OSStatus \(handlerStatus)).")
        }

        let sig: OSType = 0x53414547 // 'SAEG'
        let mappings: [(UInt32, UInt32, String)] = [
            (1, UInt32(kVK_F6), "F6"),
            (2, UInt32(kVK_F7), "F7"),
            (3, UInt32(kVK_F8), "F8"),
            (4, UInt32(kVK_F9), "F9"),
            (5, UInt32(kVK_F10), "F10")
        ]
        for (id, vk, label) in mappings {
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: sig, id: id)
            let status = RegisterEventHotKey(vk, 0, hkID, GetApplicationEventTarget(), 0, &ref)
            if status != noErr {
                log("⚠️ Could not register hotkey \(label) (OSStatus \(status)). Use Fn+\(label) if media keys are enabled.")
            } else {
                hotKeyRefs.append(ref)
            }
        }
    }

    private func startTimers() {
        uiTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self = self, self.isRunning else { return }
            let sec = Int(Date().timeIntervalSince(self.startTime))
            let h = sec / 3600
            let m = (sec % 3600) / 60
            let s = sec % 60
            self.lblElapsedTime.stringValue = String(format: "Elapsed: %02d:%02d:%02d", h, m, s)
        }

        radarTimer = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let m = self.activeMode
            if m == .fishing || m == .tundra || m == .batSwitchOnly { return }

            self.radarBusyLock.lock()
            if self.isRadarTimerBusy {
                self.radarBusyLock.unlock()
                return
            }
            self.isRadarTimerBusy = true
            self.radarBusyLock.unlock()

            self.radarQueue.async { [weak self] in
                guard let self = self else { return }
                defer {
                    self.radarBusyLock.lock()
                    self.isRadarTimerBusy = false
                    self.radarBusyLock.unlock()
                }
                var red = 0
                let isBite = self.radar.scanForStopButton(outRedCount: &red)
                self.updateRadarLabel(detected: isBite, redCount: red, force: true)
            }
        }
    }

    private func updateRadarLabel(detected: Bool, redCount: Int, force: Bool = false) {
        let now = Date()
        if !force && now.timeIntervalSince(lastRadarUiUpdate) < 0.25 { return }
        lastRadarUiUpdate = now
        DispatchQueue.main.async {
            if detected {
                self.lblRadar.stringValue = "Radar Status: [MINIGAME STOP BUTTON DETECTED! (\(redCount) red px)]"
                self.lblRadar.textColor = self.colGreen
            } else {
                self.lblRadar.stringValue = "Radar Status: Waiting for bite (\(redCount) red px in scan zone)"
                self.lblRadar.textColor = self.colTeal
            }
        }
    }

    @objc private func onToggleFishingClick() { toggleFishingBot() }
    @objc private func onToggleTreadmillClick() { toggleTreadmillBot() }
    @objc private func onToggleTundraClick() { toggleTundraBot() }
    @objc private func onToggleBatSwitchClick() { toggleBatSwitchBot() }
    @objc private func onClearLog() { txtLog.string = "" }
    @objc private func onTestClicks() { doTurboClickTest() }

    @objc private func onTestRadar() {
        radarQueue.async { [weak self] in
            guard let self = self else { return }
            var red = 0
            var threshold = 40
            let detected = self.radar.scanForStopButton(outRedCount: &red, outThreshold: &threshold)
            let bounds = CGDisplayBounds(CGMainDisplayID())
            let msg = "STOP Button Detected: \(detected ? "YES (Minigame Active)" : "NO (Waiting)")\nRed Pixels: \(red) (Threshold: \(threshold))\nDisplay Points: \(Int(bounds.width))x\(Int(bounds.height))"
            self.log(msg.replacingOccurrences(of: "\n", with: " | "))
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Radar Test"
                alert.informativeText = msg
                alert.runModal()
            }
        }
    }

    @objc private func onTestCreatureScan() {
        syncSettingsFromUI(save: true)
        let settings = currentSettings()
        radarQueue.async { [weak self] in
            guard let self = self else { return }
            var tx = 0, ty = 0, px = 0
            let found = self.radar.scanForCreatureCluster(settings: settings, outX: &tx, outY: &ty, outPx: &px)
            let msg = found
                ? "Creature Cluster FOUND!\nCenter: X=\(tx), Y=\(ty)\nDensity: \(px) px"
                : "No creature cluster detected right now.\nTip: Use 'Pick Color (3s)' directly over a monster."
            self.log(msg.replacingOccurrences(of: "\n", with: " | "))
            DispatchQueue.main.async {
                let alert = NSAlert()
                alert.messageText = "Creature Scan Test"
                alert.informativeText = msg
                alert.runModal()
            }
        }
    }

    @objc private func onPickPoint() {
        log("Move mouse over the fishing water in Roblox! Picking in 3 seconds...")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self = self else { return }
            let loc = CGEvent(source: nil)?.location ?? .zero
            self.txtCastX.stringValue = "\(Int(loc.x))"
            self.txtCastY.stringValue = "\(Int(loc.y))"
            self.syncSettingsFromUI(save: true)
            NSSound.beep()
            self.log("Picked Cast Target: X=\(Int(loc.x)), Y=\(Int(loc.y)) (Saved)")
        }
    }

    @objc private func onPickCreatureColor() {
        log("Hover mouse directly over a Tundra creature in Roblox! Sampling color in 3 seconds...")
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self = self else { return }
            let loc = CGEvent(source: nil)?.location ?? .zero
            self.radarQueue.async { [weak self] in
                guard let self = self else { return }
                if let c = self.radar.sampleColorAt(point: loc) {
                    DispatchQueue.main.async {
                        self.customColorR = c.r
                        self.customColorG = c.g
                        self.customColorB = c.b
                        self.updateCustomColorUI()
                        self.popScanMode.selectItem(at: 2)
                        self.syncSettingsFromUI(save: true)
                        NSSound.beep()
                        self.log("Picked Creature Color at (\(Int(loc.x)),\(Int(loc.y))): RGB(\(c.r), \(c.g), \(c.b))")
                    }
                } else {
                    self.log("Failed to sample color (check Screen Recording permission).")
                }
            }
        }
    }

    @objc private func onTestCamRotate() {
        log("Switch to Roblox! Testing smooth camera rotation in 2 seconds...")
        syncSettingsFromUI(save: true)
        let settings = currentSettings()
        Thread {
            Thread.sleep(forTimeInterval: 2.0)
            self.performSmoothCameraRotate(settings: settings, runId: nil)
        }.start()
    }

    func toggleFishingBot() {
        if isRunning { stopAllBots() } else { startFishingBot() }
    }

    func toggleTreadmillBot() {
        if isRunning { stopAllBots() } else { startTreadmillBot() }
    }

    func toggleTundraBot() {
        if isRunning { stopAllBots() } else { startTundraBot() }
    }

    func toggleBatSwitchBot() {
        if isRunning { stopAllBots() } else { startBatSwitchOnlyBot() }
    }

    private func beginRun(mode: BotMode) -> UInt64? {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !_isRunning else { return nil }
        _isRunning = true
        _activeMode = mode
        _runGeneration &+= 1
        return _runGeneration
    }

    private func isActiveRun(_ runId: UInt64) -> Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isRunning && _runGeneration == runId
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

    private func setHeaderState(_ mode: BotMode) {
        btnToggleFishing.isEnabled   = (mode == .idle || mode == .fishing)
        btnToggleTreadmill.isEnabled = (mode == .idle || mode == .treadmill)
        btnToggleTundra.isEnabled    = (mode == .idle || mode == .tundra)
        btnToggleBatSwitch.isEnabled = (mode == .idle || mode == .batSwitchOnly)

        setButtonStyle(btnToggleFishing,   title: mode == .fishing       ? "STOP FISH (F6)"   : "FISHING (F6)",     bg: mode == .fishing       ? colRed : colGreen,  fg: .black)
        setButtonStyle(btnToggleTreadmill, title: mode == .treadmill     ? "STOP TREAD (F8)"  : "TREADMILL (F8)",   bg: mode == .treadmill     ? colRed : colBlue,   fg: .black)
        setButtonStyle(btnToggleTundra,    title: mode == .tundra        ? "STOP TUNDRA (F9)" : "TUNDRA (F9)",      bg: mode == .tundra        ? colRed : colCyan,   fg: .black)
        setButtonStyle(btnToggleBatSwitch, title: mode == .batSwitchOnly ? "STOP BATS (F10)"  : "BAT SWITCH (F10)", bg: mode == .batSwitchOnly ? colRed : colPurple, fg: .black)
    }

    private func startFishingBot() {
        syncSettingsFromUI(save: true)
        guard let runId = beginRun(mode: .fishing) else { return }

        startTime = Date()
        setHeaderState(.fishing)
        lblFishCount.stringValue = "Fish Caught: \(fishCaught)"
        lblStatus.stringValue = "STATUS: FISHING RUNNING (Press F6 to Stop)"
        lblStatus.textColor = colGreen
        log("Fishing Bot STARTED! Focus Roblox within 1.5s...")
        NSSound.beep()

        let t = Thread { [weak self] in self?.fishingLoop(runId: runId) }
        workerThread = t
        t.start()
    }

    private func startTreadmillBot() {
        syncSettingsFromUI(save: true)
        guard let runId = beginRun(mode: .treadmill) else { return }

        startTime = Date()
        setHeaderState(.treadmill)
        lblFishCount.stringValue = "Cam Rotates: \(camRotationsDone)"
        lblStatus.stringValue = "STATUS: TREADMILL AFK RUNNING (Press F8 to Stop)"
        lblStatus.textColor = colBlue
        log("Treadmill Speed AFK Mode STARTED! Stand on treadmill in Roblox.")
        NSSound.beep()

        let t = Thread { [weak self] in self?.treadmillLoop(runId: runId) }
        workerThread = t
        t.start()
    }

    private func startTundraBot() {
        syncSettingsFromUI(save: true)
        guard let runId = beginRun(mode: .tundra) else { return }

        startTime = Date()
        setHeaderState(.tundra)
        lblFishCount.stringValue = "Tundra Cycles: \(tundraCycles)"
        lblStatus.stringValue = "STATUS: TUNDRA AFK RUNNING (Press F9 to Stop)"
        lblStatus.textColor = colCyan
        let s = currentSettings()
        log("Tundra AFK STARTED! Bats=[\(s.batSlots)], Scan=\(s.tundraScanEnabled ? "ON" : "OFF"), IdleMove=\(s.tundraIdleSec)s. Focus Roblox within 1.5s!")
        NSSound.beep()

        let t = Thread { [weak self] in self?.tundraLoop(runId: runId) }
        workerThread = t
        t.start()
    }

    private func startBatSwitchOnlyBot() {
        syncSettingsFromUI(save: true)
        guard let runId = beginRun(mode: .batSwitchOnly) else { return }

        startTime = Date()
        setHeaderState(.batSwitchOnly)
        lblFishCount.stringValue = "Bat Switches: \(manualBatSwitches)"
        let s = currentSettings()
        lblStatus.stringValue = s.batOnlyAutoClick ? "STATUS: BAT SWITCH + AUTO-CLICK (F10 Stop)" : "STATUS: BAT SWITCH ON YOUR SWINGS (F10 Stop)"
        lblStatus.textColor = colPurple
        lblRadar.stringValue = "Bat Switch Mode: Active (Manual combat — no auto-walk or camera lock)"
        lblRadar.textColor = colPurple
        log("Bat Switch Only STARTED! Bats=[\(s.batSlots)]. Switch into Roblox!")
        NSSound.beep()

        let t = Thread { [weak self] in self?.batSwitchOnlyLoop(runId: runId) }
        workerThread = t
        t.start()
    }

    private func stopAllBots() {
        stateLock.lock()
        guard _isRunning else {
            stateLock.unlock()
            return
        }
        _isRunning = false
        _activeMode = .idle
        _runGeneration &+= 1
        stateLock.unlock()

        setHeaderState(.idle)
        lblStatus.stringValue = "STATUS: STOPPED (F6=Fish | F8=Treadmill | F9=Tundra | F10=Bat Switch)"
        lblStatus.textColor = colYellow
        log("Bot STOPPED.")
        NSSound.beep()
    }

    func doTurboClickTest() {
        stateLock.lock()
        if _isTestClicking {
            stateLock.unlock()
            return
        }
        _isTestClicking = true
        stateLock.unlock()

        log("Sending 20 TURBO clicks instantly right now!")
        Thread { [weak self] in
            defer {
                if let self = self {
                    self.stateLock.lock()
                    self._isTestClicking = false
                    self.stateLock.unlock()
                }
            }
            let pt = CGEvent(source: nil)?.location ?? .zero
            Self.moveCursorSafely(to: pt)
            Thread.sleep(forTimeInterval: 0.02)
            for _ in 0..<20 {
                Self.postLeftMouse(down: true, at: pt)
                Thread.sleep(forTimeInterval: 0.012)
                Self.postLeftMouse(down: false, at: pt)
                Thread.sleep(forTimeInterval: 0.018)
            }
            DispatchQueue.main.async {
                NSSound.beep()
                self?.log("20 Turbo clicks finished!")
            }
        }.start()
    }

    // MARK: - Tundra & Bat Switch Loops
    private func parseBatKeys(_ text: String) -> [CGKeyCode] {
        let seps = CharacterSet(charactersIn: ", ;-|")
        let tokens = text.components(separatedBy: seps).filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        var keys: [CGKeyCode] = []
        for tok in tokens {
            if let k = keyCodeOptional(for: tok) {
                keys.append(k)
            }
        }
        return keys
    }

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
            DispatchQueue.main.syncIfNeeded {
                ourAppActive = NSApp.isActive
            }

            if settings.batOnlyAutoClick {
                if !ourAppActive {
                    let pt = CGEvent(source: nil)?.location ?? .zero
                    Self.postLeftMouse(down: true, at: pt)
                    Thread.sleep(forTimeInterval: 0.022)
                    Self.postLeftMouse(down: false, at: pt)

                    var swDelay = Double(settings.batSwitchDelayMs) / 1000.0
                    if settings.randomize { swDelay = max(0.035, swDelay + Double(Int.random(in: -10...15)) / 1000.0) }
                    guard sleepInterruptibly(swDelay, runId: runId) else { break }

                    let keyToEquip = batKeys[batIndex % batKeys.count]
                    batIndex = (batIndex + 1) % batKeys.count
                    Self.pressKey(keyToEquip, holdMs: 35)
                    manualBatSwitches += 1
                    updateCountLabel("Bat Switches: \(manualBatSwitches)")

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
                    var waitSwap = Double(settings.batSwitchDelayMs) / 1000.0
                    if settings.randomize { waitSwap = max(0.035, waitSwap + Double(Int.random(in: -10...12)) / 1000.0) }
                    guard sleepInterruptibly(waitSwap, runId: runId) else { break }

                    let nextBatKey = batKeys[batIndex % batKeys.count]
                    batIndex = (batIndex + 1) % batKeys.count
                    Self.pressKey(nextBatKey, holdMs: 35)
                    lastSwitchTime = Date()
                    manualBatSwitches += 1
                    updateCountLabel("Bat Switches: \(manualBatSwitches)")
                }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
    }

    private func executeBatCycle(settings: BotSettings, runId: UInt64, batKeys: [CGKeyCode], batIndex: inout Int) {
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

            var swingDelay = Double(settings.batSwingDelayMs) / 1000.0
            if settings.randomize { swingDelay = max(0.045, swingDelay + Double(Int.random(in: -20...25)) / 1000.0) }
            guard sleepInterruptibly(swingDelay, runId: runId) else { return }
        }

        if settings.batCycleEnabled && !batKeys.isEmpty {
            let keyToEquip = batKeys[batIndex % batKeys.count]
            batIndex = (batIndex + 1) % batKeys.count
            Self.pressKey(keyToEquip, holdMs: 40)

            var swDelay = Double(settings.batSwitchDelayMs) / 1000.0
            if settings.randomize { swDelay = max(0.035, swDelay + Double(Int.random(in: -12...18)) / 1000.0) }
            guard sleepInterruptibly(swDelay, runId: runId) else { return }
        }

        tundraCycles += 1
        updateCountLabel("Tundra Cycles: \(tundraCycles)")
    }

    private func performIdleForwardBackStep(settings: BotSettings, runId: UInt64, nextForward: inout Bool) {
        let vk = nextForward ? UInt16(kVK_ANSI_W) : UInt16(kVK_ANSI_S)
        let dirName = nextForward ? "FORWARD (W)" : "BACKWARD (S)"
        nextForward.toggle()

        var holdMs = settings.tundraMoveHoldMs
        if settings.randomize { holdMs = max(100, holdMs + Int.random(in: -60...80)) }

        log("Idle threshold (\(settings.tundraIdleSec)s) reached -> stepping \(dirName) for \(holdMs)ms...")
        setStatus("STATUS: TUNDRA - Patrol Step \(dirName)...", color: colYellow)
        holdKeyInterruptibly(vk, seconds: Double(holdMs) / 1000.0, runId: runId)
        guard isActiveRun(runId) else { return }

        if settings.tundraJumpEnabled {
            Self.pressKey(UInt16(kVK_Space), holdMs: 55)
            guard sleepInterruptibly(0.15, runId: runId) else { return }
        }

        if settings.tundraScanEnabled {
            steerCameraHorizontal(totalDeltaPx: Bool.random() ? 95 : -95, runId: runId)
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

            if settings.tundraScanEnabled {
                var tx = 0, ty = 0, px = 0
                let found = radar.scanForCreatureCluster(settings: settings, outX: &tx, outY: &ty, outPx: &px)

                DispatchQueue.main.async {
                    if found {
                        self.lblRadar.stringValue = "Creature Radar: LOCKED at (\(tx),\(ty)) [\(px) px]"
                        self.lblRadar.textColor = self.colGreen
                    } else {
                        let left = max(0, settings.tundraIdleSec - Int(Date().timeIntervalSince(lastActiveTime)))
                        self.lblRadar.stringValue = "Creature Radar: Scanning... (Idle step in \(left)s)"
                        self.lblRadar.textColor = self.colTeal
                    }
                }

                if found {
                    lastActiveTime = Date()
                    let bounds = CGDisplayBounds(CGMainDisplayID())
                    let centerX = Int(bounds.midX)
                    let dx = tx - centerX
                    setStatus("STATUS: TUNDRA - Moving to Creature (dx=\(dx), \(px)px)", color: colGreen)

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
                    if settings.tundraPatrolEnabled && idleElapsed >= Double(settings.tundraIdleSec) {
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
                let left = max(0, settings.tundraIdleSec - Int(Date().timeIntervalSince(lastActiveTime)))
                setStatus("STATUS: TUNDRA - Bat Switch Active (Move in \(left)s)", color: colCyan)
                DispatchQueue.main.async {
                    self.lblRadar.stringValue = "Creature Radar: OFF (Continuous Bat Switch + Idle Move)"
                    self.lblRadar.textColor = self.fgText
                }

                executeBatCycle(settings: settings, runId: runId, batKeys: batKeys, batIndex: &batIndex)
                guard isActiveRun(runId) else { break }

                if settings.tundraPatrolEnabled && Date().timeIntervalSince(lastActiveTime) >= Double(settings.tundraIdleSec) {
                    performIdleForwardBackStep(settings: settings, runId: runId, nextForward: &nextForward)
                    lastActiveTime = Date()
                }
            }
        }
    }

    // MARK: - Treadmill & Fishing Loops
    private func treadmillLoop(runId: UInt64) {
        guard sleepInterruptibly(2.0, runId: runId) else { return }
        if isActiveRun(runId) {
            setStatus("STATUS: Treadmill Mode - Rotating Camera...", color: colGreen)
            performSmoothCameraRotate(settings: currentSettings(), runId: runId)
            updateCountLabel("Cam Rotates: \(camRotationsDone)")
        }

        while isActiveRun(runId) {
            let settings = currentSettings()
            let maxS = max(settings.camMinSec, settings.camMaxSec)
            let waitSec = Int.random(in: settings.camMinSec...maxS)
            log("Staying on treadmill (zero WASD). Next camera rotate in \(waitSec)s...")

            let target = Date().addingTimeInterval(TimeInterval(waitSec))
            while isActiveRun(runId) && Date() < target {
                let rem = max(0, Int(ceil(target.timeIntervalSinceNow)))
                setStatus("STATUS: TREADMILL AFK (Next Camera Rotate in \(rem)s)", color: colBlue)
                _ = sleepInterruptibly(0.5, runId: runId)
            }
            guard isActiveRun(runId) else { break }

            setStatus("STATUS: Treadmill Mode - Rotating Camera...", color: colGreen)
            performSmoothCameraRotate(settings: currentSettings(), runId: runId)
            updateCountLabel("Cam Rotates: \(camRotationsDone)")
        }
    }

    private func fishingLoop(runId: UInt64) {
        guard sleepInterruptibly(1.5, runId: runId) else { return }
        var nextCamAt = Date().addingTimeInterval(TimeInterval(randomCamInterval(currentSettings())))

        while isActiveRun(runId) {
            let settings = currentSettings()

            var initialRed = 0
            let initialDetected = radar.scanForStopButton(outRedCount: &initialRed)
            updateRadarLabel(detected: initialDetected, redCount: initialRed)
            if initialDetected {
                let defaultPt = CGPoint(x: settings.castX, y: settings.castY)
                reelInFish(settings: settings, clickPt: defaultPt, runId: runId)
                continue
            }

            if settings.enableAntiAfk && Date() >= nextCamAt {
                setStatus("STATUS: Anti-AFK Smooth Camera Rotate...", color: colTeal)
                performSmoothCameraRotate(settings: settings, runId: runId)
                nextCamAt = Date().addingTimeInterval(TimeInterval(randomCamInterval(settings)))
                guard sleepInterruptibly(0.35, runId: runId) else { break }
            }
            guard isActiveRun(runId) else { break }

            setStatus(String(format: "STATUS: Charging Cast (%.2fs)...", settings.castHoldSec), color: fgText)
            if settings.enable2xGlitch {
                let rodVK = keyCode(for: settings.rodKey, fallback: UInt16(kVK_ANSI_9))
                let swapVK = keyCode(for: settings.swapKey, fallback: UInt16(kVK_ANSI_3))
                Self.pressKey(rodVK, holdMs: 50)
                guard sleepInterruptibly(0.15, runId: runId) else { break }
                Self.pressKey(swapVK, holdMs: 50)
                guard sleepInterruptibly(1.45, runId: runId) else { break }
            }
            guard isActiveRun(runId) else { break }

            var aimX = settings.castX
            var aimY = settings.castY
            if settings.randomize {
                aimX += Double(Int.random(in: -3...3))
                aimY += Double(Int.random(in: -3...3))
            }
            let aimPt = CGPoint(x: aimX, y: aimY)
            Self.moveCursorSafely(to: aimPt)
            guard sleepInterruptibly(0.08, runId: runId) else { break }

            var holdMs = Int(settings.castHoldSec * 1000.0)
            if settings.randomize { holdMs = max(150, holdMs + Int.random(in: -25...25)) }

            Self.postLeftMouse(down: true, at: aimPt)
            let holdCompleted = sleepInterruptibly(Double(holdMs) / 1000.0, runId: runId)
            Self.postLeftMouse(down: false, at: aimPt)
            guard holdCompleted else { break }

            log("Casted rod (\(holdMs)ms hold). Waiting up to \(String(format: "%.2f", settings.timeoutSec))s for bite...")
            setStatus("STATUS: Line in Water - Waiting for Bite...", color: colYellow)
            guard sleepInterruptibly(1.0, runId: runId) else { break }

            let waitStart = Date()
            var biteDetected = false
            while isActiveRun(runId) && Date().timeIntervalSince(waitStart) < settings.timeoutSec {
                var r = 0
                let hit1 = radar.scanForStopButton(outRedCount: &r)
                updateRadarLabel(detected: hit1, redCount: r)
                if hit1 {
                    guard sleepInterruptibly(0.025, runId: runId) else { break }
                    let hit2 = radar.scanForStopButton(outRedCount: &r)
                    updateRadarLabel(detected: hit2, redCount: r)
                    if hit2 {
                        biteDetected = true
                        break
                    }
                }
                guard sleepInterruptibly(0.025, runId: runId) else { break }
            }
            guard isActiveRun(runId) else { break }

            if biteDetected {
                reelInFish(settings: settings, clickPt: aimPt, runId: runId)
            } else {
                log("No bite after timeout. Pulling bobber out of water to reset...")
                setStatus("STATUS: Resetting Line...", color: colRed)
                Self.moveCursorSafely(to: aimPt)
                Thread.sleep(forTimeInterval: 0.02)
                Self.postLeftMouse(down: true, at: aimPt)
                Thread.sleep(forTimeInterval: 0.05)
                Self.postLeftMouse(down: false, at: aimPt)
                _ = sleepInterruptibly(1.3, runId: runId)
            }
        }
    }

    private func reelInFish(settings: BotSettings, clickPt: CGPoint, runId: UInt64) {
        setStatus("STATUS: BITE DETECTED! TURBO REELING!", color: colGreen)
        log("Bite confirmed! Turbo clicking while STOP button is active...")

        var clicks = 0
        Self.moveCursorSafely(to: clickPt)
        while isActiveRun(runId) && clicks < settings.maxClicks {
            if clicks >= 4 {
                var r = 0
                let hit1 = radar.scanForStopButton(outRedCount: &r)
                updateRadarLabel(detected: hit1, redCount: r)
                if !hit1 {
                    guard sleepInterruptibly(0.025, runId: runId) else { break }
                    let hit2 = radar.scanForStopButton(outRedCount: &r)
                    updateRadarLabel(detected: hit2, redCount: r)
                    if !hit2 { break }
                }
            }
            Self.postLeftMouse(down: true, at: clickPt)
            Thread.sleep(forTimeInterval: 0.012)
            Self.postLeftMouse(down: false, at: clickPt)
            clicks += 1
            guard sleepInterruptibly(Double(settings.clickSpeedMs) / 1000.0, runId: runId) else { break }
        }

        guard isActiveRun(runId) else { return }

        fishCaught += 1
        updateCountLabel("Fish Caught: \(fishCaught)")
        setStatus("STATUS: Fish Caught! Waiting for reward popup...", color: colTeal)
        let waitMs = Int(settings.postCatchWaitSec * 1000.0)
        log("Caught Fish #\(fishCaught) in \(clicks) clicks! Waiting \(waitMs)ms...")
        _ = sleepInterruptibly(settings.postCatchWaitSec, runId: runId)
    }

    // MARK: - Smooth Right-Click Camera Rotate & Steer
    private func performSmoothCameraRotate(settings: BotSettings, runId: UInt64?) {
        let shouldContinue: () -> Bool = {
            if let id = runId { return self.isActiveRun(id) }
            return true
        }
        let pauseStep: (Double) -> Bool = { secs in
            if let id = runId { return self.sleepInterruptibly(secs, runId: id) }
            Thread.sleep(forTimeInterval: secs)
            return true
        }

        guard shouldContinue() else { return }

        let bounds = CGDisplayBounds(CGMainDisplayID())
        let startX = bounds.midX + Double(Int.random(in: -35...35))
        let startY = bounds.height * 0.38 + Double(Int.random(in: -20...20))
        var curPt = CGPoint(x: startX, y: startY)

        Self.moveCursorSafely(to: curPt)
        guard pauseStep(0.06) else { return }

        var totalPx = settings.camDragPx
        if settings.randomize {
            totalPx = max(40, totalPx + Int.random(in: -25...35))
        }
        let dir = Bool.random() ? 1 : -1
        let steps = 16
        let stepDx = Double((totalPx / steps) * dir)
        let stepDy = Double(Int.random(in: -1...1))

        Self.postRightMouse(type: .rightMouseDown, at: curPt, dx: 0, dy: 0)
        var rightDown = true
        defer {
            if rightDown {
                Self.postRightMouse(type: .rightMouseUp, at: curPt, dx: 0, dy: 0)
            }
        }

        guard pauseStep(0.055) else { return }

        var walkedSteps = 0
        for _ in 0..<steps {
            guard shouldContinue() else { break }
            curPt.x += stepDx
            curPt.y += stepDy
            Self.postRightMouse(type: .rightMouseDragged, at: curPt, dx: Int64(stepDx), dy: Int64(stepDy))
            walkedSteps += 1
            if !pauseStep(0.014) { break }
        }

        if shouldContinue() {
            _ = pauseStep(Double(Int.random(in: 120...250)) / 1000.0)
        }

        for _ in 0..<walkedSteps {
            curPt.x -= stepDx
            curPt.y -= stepDy
            Self.postRightMouse(type: .rightMouseDragged, at: curPt, dx: Int64(-stepDx), dy: Int64(-stepDy))
            Thread.sleep(forTimeInterval: 0.014)
        }

        Thread.sleep(forTimeInterval: 0.045)
        Self.postRightMouse(type: .rightMouseUp, at: curPt, dx: 0, dy: 0)
        rightDown = false

        guard shouldContinue() else { return }

        if settings.camArrowAssist {
            guard pauseStep(0.08) else { return }
            let first = dir > 0 ? UInt16(kVK_RightArrow) : UInt16(kVK_LeftArrow)
            let second = dir > 0 ? UInt16(kVK_LeftArrow) : UInt16(kVK_RightArrow)
            let hold = Int.random(in: 85...140)
            Self.pressKey(first, holdMs: hold)
            guard pauseStep(0.09) else { return }
            Self.pressKey(second, holdMs: hold)
        }

        camRotationsDone += 1
        log("Camera Rotate #\(camRotationsDone) complete (\(abs(Int(stepDx) * steps))pt sweep & return).")
    }

    private func steerCameraHorizontal(totalDeltaPx: Int, runId: UInt64) {
        guard totalDeltaPx != 0 && isActiveRun(runId) else { return }
        let bounds = CGDisplayBounds(CGMainDisplayID())
        var curPt = CGPoint(x: bounds.midX, y: bounds.height * 0.42)
        Self.moveCursorSafely(to: curPt)
        guard sleepInterruptibly(0.03, runId: runId) else { return }

        Self.postRightMouse(type: .rightMouseDown, at: curPt, dx: 0, dy: 0)
        var rightDown = true
        defer {
            if rightDown {
                Self.postRightMouse(type: .rightMouseUp, at: curPt, dx: 0, dy: 0)
            }
        }
        guard sleepInterruptibly(0.03, runId: runId) else { return }

        let steps = 6
        let stepDx = totalDeltaPx / steps
        let remDx = totalDeltaPx - (stepDx * steps)
        for i in 0..<steps {
            guard isActiveRun(runId) else { break }
            let d = stepDx + (i == 0 ? remDx : 0)
            curPt.x += Double(d)
            Self.postRightMouse(type: .rightMouseDragged, at: curPt, dx: Int64(d), dy: 0)
            if !sleepInterruptibly(0.014, runId: runId) { break }
        }
        Thread.sleep(forTimeInterval: 0.025)
        Self.postRightMouse(type: .rightMouseUp, at: curPt, dx: 0, dy: 0)
        rightDown = false
    }

    private func randomCamInterval(_ s: BotSettings) -> Int {
        let maxS = max(s.camMinSec, s.camMaxSec)
        return Int.random(in: s.camMinSec...maxS)
    }

    // MARK: - Low-level CGEvent Helpers (.cgSessionEventTap + zero suppression delay)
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

    private func keyCodeOptional(for text: String) -> UInt16? {
        guard let ch = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().first else { return nil }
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
        if let code = map[ch] { return UInt16(code) }
        return nil
    }

    private func keyCode(for text: String, fallback: UInt16) -> UInt16 {
        return keyCodeOptional(for: text) ?? fallback
    }

    // MARK: - Thread-safe UI Updates
    private func setStatus(_ text: String, color: NSColor) {
        DispatchQueue.main.async {
            self.lblStatus.stringValue = text
            self.lblStatus.textColor = color
        }
    }

    private func updateCountLabel(_ text: String) {
        DispatchQueue.main.async {
            self.lblFishCount.stringValue = text
        }
    }

    private func log(_ message: String) {
        let line = "[\(logDateFormatter.string(from: Date()))] \(message)\n"
        DispatchQueue.main.async {
            guard let storage = self.txtLog.textStorage else { return }
            if storage.length > 12000 {
                storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - 6000))
            }
            let attrs: [NSAttributedString.Key: Any] = [
                .foregroundColor: self.colGreen,
                .font: self.txtLog.font ?? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            ]
            storage.append(NSAttributedString(string: line, attributes: attrs))
            self.txtLog.scrollToEndOfDocument(nil)
        }
    }
}

private extension DispatchQueue {
    func syncIfNeeded<T>(_ block: () -> T) -> T {
        if Thread.isMainThread { return block() }
        return DispatchQueue.main.sync(execute: block)
    }
}

// MARK: - App Entry Point
let app = NSApplication.shared
app.setActivationPolicy(.regular)
if #available(macOS 14.0, *) {
    let delegate = BotAppController()
    app.delegate = delegate
    app.run()
} else {
    let alert = NSAlert()
    alert.messageText = "macOS 14.0+ Required"
    alert.informativeText = "This app uses Apple ScreenCaptureKit, which requires macOS 14 Sonoma or newer."
    alert.runModal()
}
