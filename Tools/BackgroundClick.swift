// 自动化指令 · 后台鼠标注入
//
// 目标 App 不需要成为 WindowServer 前台，也不需要抬升窗口：
//  1. 用 SLPSPostEventRecordTo 发送 focus-without-raise 记录，让目标窗口在
//     目标进程内部成为 key window（AppKit 激活状态、窗口层级、当前 Space 都不变）。
//  2. 用 SLEventSetIntegerValueField 写入 Chromium 需要的完整字段（gesture phase、
//     click state、target pid、window number、click group、window under pointer 等），
//     以及窗口内坐标（CGEventSetWindowLocation）。
//  3. 先移动鼠标到目标、在 (-1,-1) 投递一次 primer 点击，再在目标位置投递真实
//     按下/抬起；同时走 SLEventPostToPid 和公开的 CGEventPostToPid 两条通道。
//  4. 结束时撤销 key window 和合成激活状态。
//
// 用法：
//   bgclick <pid> <windowID> <screenX> <screenY> <winX> <winY> <winW> <winH> begin
//   bgclick <pid> <windowID> <screenX> <screenY> <winX> <winY> <winW> <winH> click
//   bgclick <pid> <windowID> <screenX> <screenY> <winX> <winY> <winW> <winH> scroll <lines> [times]
//   bgclick <pid> <windowID> <screenX> <screenY> <winX> <winY> <winW> <winH> move
//   bgclick <pid> <windowID> <screenX> <screenY> <winX> <winY> <winW> <winH> end

import Cocoa
import CoreGraphics
import Darwin

typealias PostEventRecord = @convention(c) (UnsafeRawPointer?, UnsafePointer<UInt8>?) -> Int32
typealias GetProcessForPIDFn = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Int32
typealias SetIntegerField = @convention(c) (UnsafeMutableRawPointer?, UInt32, Int64) -> Void
typealias SkyPostToPid = @convention(c) (Int32, UnsafeMutableRawPointer?) -> Void
typealias SetWindowLocation = @convention(c) (UnsafeMutableRawPointer?, Double, Double) -> Void

private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
private let appServices = dlopen("/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices", RTLD_LAZY)

private func resolve<T>(_ handle: UnsafeMutableRawPointer?, _ name: String, _ type: T.Type) -> T? {
    guard let symbol = dlsym(handle, name) else { return nil }
    return unsafeBitCast(symbol, to: T.self)
}

private let postRecord = resolve(skyLight, "SLPSPostEventRecordTo", PostEventRecord.self)
private let getPSN = resolve(appServices, "GetProcessForPID", GetProcessForPIDFn.self)
private let setIntegerField = resolve(skyLight, "SLEventSetIntegerValueField", SetIntegerField.self)
private let skyPost = resolve(skyLight, "SLEventPostToPid", SkyPostToPid.self)
private let setWindowLocation = resolve(skyLight, "CGEventSetWindowLocation", SetWindowLocation.self)

private enum EventField {
    static let gesturePhase: UInt32 = 0
    static let clickState: UInt32 = 1
    static let buttonNumber: UInt32 = 3
    static let subtype: UInt32 = 7
    static let targetPID: UInt32 = 40
    static let windowNumber: UInt32 = 51
    static let clickGroupID: UInt32 = 58
    static let windowUnderPointer: UInt32 = 91
    static let handlingWindowUnderPointer: UInt32 = 92
}

private func appKitEvent(pid: pid_t, windowID: Int, subtype: NSEvent.EventSubtype) {
    guard let event = NSEvent.otherEvent(
        with: .appKitDefined,
        location: .zero,
        modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime,
        windowNumber: windowID,
        context: nil,
        subtype: Int16(subtype.rawValue),
        data1: 0,
        data2: 0
    ), let cgEvent = event.cgEvent else { return }
    cgEvent.postToPid(pid)
}

private func activationRecord(windowID: Int, focused: Bool) -> [UInt8] {
    var record = [UInt8](repeating: 0, count: 0xF8)
    record[0x04] = 0xF8
    record[0x08] = 0x0D
    record[0x3C] = UInt8(truncatingIfNeeded: windowID)
    record[0x3D] = UInt8(truncatingIfNeeded: windowID >> 8)
    record[0x3E] = UInt8(truncatingIfNeeded: windowID >> 16)
    record[0x3F] = UInt8(truncatingIfNeeded: windowID >> 24)
    record[0x8A] = focused ? 0x01 : 0x02
    return record
}

private func keyWindowRecords(windowID: Int) -> [[UInt8]] {
    var record = [UInt8](repeating: 0, count: 0xF8)
    record[0x04] = 0xF8
    record[0x3A] = 0x10
    record[0x3C] = UInt8(truncatingIfNeeded: windowID)
    record[0x3D] = UInt8(truncatingIfNeeded: windowID >> 8)
    record[0x3E] = UInt8(truncatingIfNeeded: windowID >> 16)
    record[0x3F] = UInt8(truncatingIfNeeded: windowID >> 24)
    for index in 0x20..<0x30 { record[index] = 0xFF }
    return [UInt8(0x01), UInt8(0x02)].map { kind in
        var copy = record
        copy[0x08] = kind
        return copy
    }
}

private func post(_ record: [UInt8], to psn: [UInt8]) -> Bool {
    guard let postRecord else { return false }
    let status = psn.withUnsafeBytes { psnBytes in
        record.withUnsafeBufferPointer { recordBytes in
            postRecord(psnBytes.baseAddress, recordBytes.baseAddress)
        }
    }
    return status == 0
}

private func processSerial(pid: pid_t) -> [UInt8]? {
    guard let getPSN else { return nil }
    var psn = [UInt8](repeating: 0, count: 8)
    let status = psn.withUnsafeMutableBytes { getPSN(pid, $0.baseAddress) }
    return status == 0 ? psn : nil
}

private func beginFocus(pid: pid_t, windowID: Int) {
    guard let psn = processSerial(pid: pid), postRecord != nil else {
        appKitEvent(pid: pid, windowID: windowID, subtype: .applicationActivated)
        return
    }
    _ = post(activationRecord(windowID: windowID, focused: true), to: psn)
    usleep(50_000)
    for record in keyWindowRecords(windowID: windowID) {
        _ = post(record, to: psn)
    }
    usleep(50_000)
    appKitEvent(pid: pid, windowID: windowID, subtype: .applicationActivated)
}

private func endFocus(pid: pid_t, windowID: Int) {
    appKitEvent(pid: pid, windowID: windowID, subtype: .applicationDeactivated)
    usleep(50_000)
    guard let psn = processSerial(pid: pid) else { return }
    _ = post(activationRecord(windowID: windowID, focused: false), to: psn)
}

private func stamp(
    _ event: CGEvent,
    pid: pid_t,
    windowID: Int,
    screen: CGPoint,
    window: CGPoint,
    clickState: Int64,
    phase: Int64,
    clickGroup: Int64
) {
    let pointer = Unmanaged.passUnretained(event).toOpaque()
    event.location = screen
    setIntegerField?(pointer, EventField.gesturePhase, phase)
    setIntegerField?(pointer, EventField.clickState, clickState)
    setIntegerField?(pointer, EventField.buttonNumber, 0)
    setIntegerField?(pointer, EventField.subtype, 3)
    setIntegerField?(pointer, EventField.targetPID, Int64(pid))
    setIntegerField?(pointer, EventField.windowNumber, Int64(windowID))
    setIntegerField?(pointer, EventField.clickGroupID, clickGroup)
    setIntegerField?(pointer, EventField.windowUnderPointer, Int64(windowID))
    setIntegerField?(pointer, EventField.handlingWindowUnderPointer, Int64(windowID))
    setWindowLocation?(pointer, window.x, window.y)
}

private func send(_ event: CGEvent, pid: pid_t) {
    let pointer = Unmanaged.passUnretained(event).toOpaque()
    skyPost?(pid, pointer)
    event.postToPid(pid)
}

private func mouseEvent(
    _ type: CGEventType,
    pid: pid_t,
    windowID: Int,
    screen: CGPoint,
    window: CGPoint,
    clickState: Int64,
    phase: Int64,
    clickGroup: Int64
) -> CGEvent? {
    guard let event = CGEvent(
        mouseEventSource: CGEventSource(stateID: .hidSystemState),
        mouseType: type,
        mouseCursorPosition: screen,
        mouseButton: .left
    ) else { return nil }
    stamp(event, pid: pid, windowID: windowID, screen: screen, window: window,
          clickState: clickState, phase: phase, clickGroup: clickGroup)
    return event
}

private let arguments = CommandLine.arguments
guard arguments.count >= 10,
      let pidValue = Int32(arguments[1]), pidValue != 0,
      let windowID = Int(arguments[2]),
      let screenX = Double(arguments[3]),
      let screenY = Double(arguments[4]),
      let winX = Double(arguments[5]),
      let winY = Double(arguments[6]),
      let winW = Double(arguments[7]),
      let winH = Double(arguments[8]) else {
    FileHandle.standardError.write(Data("bgclick: invalid arguments\n".utf8))
    exit(2)
}

let pid = pid_t(pidValue)
let mode = arguments[9]
let screenPoint = CGPoint(x: screenX, y: screenY)
let windowPoint = CGPoint(x: screenX - winX, y: screenY - winY)
let clickGroup = Int64(DispatchTime.now().uptimeNanoseconds % 1_000_000_000)

switch mode {
case "begin":
    beginFocus(pid: pid, windowID: windowID)

case "move":
    if let event = mouseEvent(.mouseMoved, pid: pid, windowID: windowID,
                              screen: screenPoint, window: windowPoint,
                              clickState: 0, phase: 2, clickGroup: clickGroup) {
        send(event, pid: pid)
    }

case "click":
    if let move = mouseEvent(.mouseMoved, pid: pid, windowID: windowID,
                             screen: screenPoint, window: windowPoint,
                             clickState: 0, phase: 2, clickGroup: clickGroup) {
        send(move, pid: pid)
        usleep(15_000)
    }
    let primer = CGPoint(x: -1, y: -1)
    if let down = mouseEvent(.leftMouseDown, pid: pid, windowID: windowID,
                             screen: primer, window: primer,
                             clickState: 1, phase: 1, clickGroup: clickGroup) {
        send(down, pid: pid)
        usleep(1_000)
    }
    if let up = mouseEvent(.leftMouseUp, pid: pid, windowID: windowID,
                           screen: primer, window: primer,
                           clickState: 1, phase: 2, clickGroup: clickGroup) {
        send(up, pid: pid)
        usleep(100_000)
    }
    if let down = mouseEvent(.leftMouseDown, pid: pid, windowID: windowID,
                             screen: screenPoint, window: windowPoint,
                             clickState: 1, phase: 3, clickGroup: clickGroup) {
        send(down, pid: pid)
        usleep(1_000)
    }
    if let up = mouseEvent(.leftMouseUp, pid: pid, windowID: windowID,
                           screen: screenPoint, window: windowPoint,
                           clickState: 1, phase: 3, clickGroup: clickGroup) {
        send(up, pid: pid)
    }

case "scroll":
    let delta = Int32(arguments.count > 10 ? arguments[10] : "-5") ?? -5
    let times = max(1, Int(arguments.count > 11 ? arguments[11] : "1") ?? 1)
    for _ in 0..<times {
        guard let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .line,
            wheelCount: 2,
            wheel1: delta,
            wheel2: 0,
            wheel3: 0
        ) else { break }
        stamp(event, pid: pid, windowID: windowID, screen: screenPoint, window: windowPoint,
              clickState: 1, phase: 3, clickGroup: clickGroup)
        send(event, pid: pid)
        usleep(80_000)
    }

case "end":
    endFocus(pid: pid, windowID: windowID)

case "oneclick":
    beginFocus(pid: pid, windowID: windowID)
    usleep(100_000)
    if let move = mouseEvent(.mouseMoved, pid: pid, windowID: windowID,
                             screen: screenPoint, window: windowPoint,
                             clickState: 0, phase: 2, clickGroup: clickGroup) {
        send(move, pid: pid); usleep(15_000)
    }
    let primer = CGPoint(x: -1, y: -1)
    for (type, phase, pause) in [(CGEventType.leftMouseDown, Int64(1), UInt32(1_000)),
                                 (.leftMouseUp, 2, 100_000),
                                 (.leftMouseDown, 3, 1_000),
                                 (.leftMouseUp, 3, 0)] {
        let point = phase == 1 || phase == 2 ? primer : screenPoint
        let local = phase == 1 || phase == 2 ? primer : windowPoint
        if let event = mouseEvent(type, pid: pid, windowID: windowID,
                                  screen: point, window: local,
                                  clickState: 1, phase: phase, clickGroup: clickGroup) {
            send(event, pid: pid)
            if pause > 0 { usleep(pause) }
        }
    }
    usleep(100_000)
    endFocus(pid: pid, windowID: windowID)

default:
    FileHandle.standardError.write(Data("bgclick: unknown mode \(mode)\n".utf8))
    exit(2)
}
