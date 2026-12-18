import AppKit
import Dispatch
import EventKit
import Foundation

struct CalendarCommand: Codable {
    var id: String
    var op: String
    var args: [String]
}

struct CalendarResult: Codable {
    var id: String
    var ok: Bool
    var output: String
    var error: String?
}

struct CalendarEventInfo {
    let calendar: String
    let uid: String
    let title: String
    let start: Date
    let end: Date
    let location: String
    let notes: String
}

final class CalendarService {
    static let shared = CalendarService()

    private let store = EKEventStore()
    private let requestURL = URL(fileURLWithPath: AppPaths.dataDirectory + "/calendar_request.json")
    private let resultURL = URL(fileURLWithPath: AppPaths.dataDirectory + "/calendar_result.json")
    private var directorySource: DispatchSourceFileSystemObject?
    private var requestRetry: DispatchWorkItem?
    private var requestRetryCount = 0
    private var authorized = false
    private var started = false
    private var storeObserver: NSObjectProtocol?
    private var lastStoreChangeAt = Date.distantPast

    /// 系统日历被改动（App 内写入、用户在“日历”里编辑）时回调。
    /// 日程看板据此立即重新读取日历，不必等用户去点刷新键。
    /// 回调在主线程触发。
    var onStoreChanged: (() -> Void)?

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        storeObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: store,
            queue: .main) { [weak self] _ in
                guard let self else { return }
                // 一次保存往往会连着发出多条通知，合并成一次刷新。
                let now = Date()
                guard now.timeIntervalSince(self.lastStoreChangeAt) > 0.4 else { return }
                self.lastStoreChangeAt = now
                self.onStoreChanged?()
            }
        if #available(macOS 14.0, *) {
            authorized = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        } else {
            authorized = EKEventStore.authorizationStatus(for: .event) == .authorized
        }
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined {
            // 只有第一次需要授权时才把窗口带到前台，之后启动不再抢焦点。
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                NSApp.activate(ignoringOtherApps: true)
                self.requestAccess()
            }
        }
        startRequestWatcher()
    }

    /// 监听 data 目录，不再用 0.25 秒定时器反复读请求文件。
    private func startRequestWatcher() {
        let directory = requestURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(directory.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename],
            queue: .global(qos: .utility))
        source.setEventHandler { [weak self] in
            guard let self,
                  FileManager.default.fileExists(atPath: self.requestURL.path) else { return }
            DispatchQueue.main.async { self.poll() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        directorySource = source
        poll()
    }

    private func requestAccess() {
        requestAccess { _ in }
    }

    private func requestAccess(_ completion: @escaping (Bool) -> Void) {
        if #available(macOS 14.0, *) {
            store.requestFullAccessToEvents { [weak self] granted, _ in
                self?.authorized = granted
                completion(granted)
            }
        } else {
            store.requestAccess(to: .event) { [weak self] granted, _ in
                self?.authorized = granted
                completion(granted)
            }
        }
    }

    func listCourseEvents(from start: Date, to end: Date,
                          completion: @escaping ([CalendarEventInfo], String?) -> Void) {
        listEvents(from: start, to: end, calendarTitles: ["课程与考试"], completion: completion)
    }

    /// Titles of system calendars the app can write to, for the schedule
    /// category settings. Asks for access the first time it is needed.
    func listWritableCalendarTitles(completion: @escaping ([String], String?) -> Void) {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .denied, .restricted:
            completion([], String(localized: "日历访问未授权，请在“系统设置 → 隐私与安全性 → 日历”中允许“自动化指令”。"))
        case .notDetermined:
            requestAccess { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.listWritableCalendarTitles(completion: completion)
                    } else {
                        completion([], String(localized: "日历访问未授权，请在“系统设置 → 隐私与安全性 → 日历”中允许“自动化指令”。"))
                    }
                }
            }
        default:
            let titles = Set(store.calendars(for: .event)
                .filter {
                    $0.allowsContentModifications
                        && $0.type != .birthday
                        && $0.type != .subscription
                }
                .map { $0.title })
            completion(titles.sorted(), nil)
        }
    }

    /// Read events directly from EventKit, without the Python request/result
    /// files (a concurrent course import must not overwrite that pair).
    func listEvents(from start: Date, to end: Date,
                    calendarTitles: [String],
                    completion: @escaping ([CalendarEventInfo], String?) -> Void) {
        let status = EKEventStore.authorizationStatus(for: .event)
        switch status {
        case .denied, .restricted:
            completion([], String(localized: "日历访问未授权，请在系统设置中允许“自动化指令”访问日历。"))
        case .notDetermined:
            requestAccess { [weak self] granted in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if granted {
                        self.listEvents(from: start, to: end, calendarTitles: calendarTitles,
                                        completion: completion)
                    } else {
                        completion([], String(localized: "日历访问未授权，请在系统设置中允许“自动化指令”访问日历。"))
                    }
                }
            }
        default:
            let allowed = Set(calendarTitles)
            let calendars = store.calendars(for: .event).filter { allowed.contains($0.title) }
            guard !calendars.isEmpty else {
                completion([], nil)
                return
            }
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            let events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
            let info = events.map {
                CalendarEventInfo(calendar: $0.calendar.title,
                                  uid: $0.eventIdentifier ?? "",
                                  title: $0.title ?? "",
                                  start: $0.startDate,
                                  end: $0.endDate,
                                  location: $0.location ?? "",
                                  notes: $0.notes ?? "")
            }
            completion(info, nil)
        }
    }

    /// Location of the event behind one schedule row.  The report's today /
    /// tomorrow rows are built from Calendar and do not always carry a
    /// location, so the edit sheet asks EventKit directly.
    func eventLocation(title: String, start: Date) -> String {
        guard authorized else { return "" }
        let day = Calendar.current.startOfDay(for: start)
        let from = Calendar.current.date(byAdding: .day, value: -1, to: day)
            ?? start.addingTimeInterval(-86400)
        let to = Calendar.current.date(byAdding: .day, value: 2, to: day)
            ?? start.addingTimeInterval(2 * 86400)
        let predicate = store.predicateForEvents(withStart: from, end: to, calendars: nil)
        return store.events(matching: predicate).first { $0.title == title }?.location ?? ""
    }

    /// Write back the time, place, notes and requirements found by the AI
    /// re-review for one existing calendar event (the exam cards).
    func updateEvent(uid: String,
                     title: String,
                     start: Date,
                     end: Date,
                     location: String,
                     notes: String,
                     allDay: Bool?,
                     completion: @escaping (Bool, String?) -> Void) {
        guard authorized else {
            completion(false, String(localized: "日历访问未授权，请在“系统设置 → 隐私与安全性 → 日历”中允许“自动化指令”。"))
            return
        }
        guard !uid.isEmpty, let event = store.event(withIdentifier: uid) else {
            completion(false, String(localized: "找不到对应的日历事件。"))
            return
        }
        event.title = title
        if let allDay {
            event.isAllDay = allDay
        }
        event.startDate = start
        event.endDate = end
        event.location = location
        event.notes = notes
        do {
            try store.save(event, span: .thisEvent, commit: true)
            completion(true, nil)
        } catch {
            completion(false, error.localizedDescription)
        }
    }

    /// Update only the title, preserving the event's time, location, notes and alarms.
    func updateEventTitle(uid: String, title: String,
                          completion: @escaping (Bool, String?) -> Void) {
        guard authorized else {
            completion(false, String(localized: "日历访问未授权，请在“系统设置 → 隐私与安全性 → 日历”中允许“自动化指令”。"))
            return
        }
        guard !uid.isEmpty, let event = store.event(withIdentifier: uid) else {
            completion(false, String(localized: "找不到对应的日历事件。"))
            return
        }
        let oldTitle = event.title
        event.title = title
        do {
            try store.save(event, span: .thisEvent, commit: true)
            completion(true, nil)
        } catch {
            event.title = oldTitle
            completion(false, error.localizedDescription)
        }
    }

    private func poll() {
        guard let data = try? Data(contentsOf: requestURL) else {
            requestRetryCount = 0
            return
        }
        guard let command = try? JSONDecoder().decode(CalendarCommand.self, from: data) else {
            scheduleRequestRetry()
            return
        }
        requestRetry?.cancel()
        requestRetry = nil
        requestRetryCount = 0
        try? FileManager.default.removeItem(at: requestURL)
        let result = execute(command)
        if let out = try? JSONEncoder().encode(result) {
            try? out.write(to: resultURL, options: .atomic)
        }
    }

    /// 请求文件可能刚写到一半；短延迟重试几次，避免漏掉请求。
    private func scheduleRequestRetry() {
        guard requestRetryCount < 5 else {
            requestRetryCount = 0
            return
        }
        requestRetryCount += 1
        requestRetry?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.poll() }
        requestRetry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func execute(_ command: CalendarCommand) -> CalendarResult {
        guard authorized else {
            requestAccess()
            return CalendarResult(id: command.id, ok: false, output: "", error: String(localized: "日历访问未授权，请在系统设置中允许“自动化指令”访问日历。"))
        }
        switch command.op {
        case "list":
            guard command.args.count >= 2,
                  let start = date(command.args[0]), let end = date(command.args[1]) else {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(localized: "list 参数无效"))
            }
            let calendars = store.calendars(for: .event).filter { $0.title == "课程与考试" }
            guard !calendars.isEmpty else { return CalendarResult(id: command.id, ok: true, output: "", error: nil) }
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: calendars)
            let events = store.events(matching: predicate).sorted { $0.startDate < $1.startDate }
            let output = events.map { event in
                [event.calendar.title, event.eventIdentifier ?? "", event.title ?? "",
                 format(event.startDate), format(event.endDate), event.notes ?? "",
                 event.location ?? "", "", event.url?.absoluteString ?? ""]
                    .joined(separator: "\u{1F}")
            }.joined(separator: "\u{1E}")
            return CalendarResult(id: command.id, ok: true, output: output, error: nil)

        case "add":
            guard command.args.count >= 6,
                  let start = date(command.args[2]), let end = date(command.args[3]) else {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(localized: "add 参数无效"))
            }
            let name = command.args[0]
            guard let calendar = store.calendars(for: .event).first(where: { $0.title == name }) else {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(format: String(localized: "找不到日历：%@"), name))
            }
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = command.args[1]
            event.startDate = start
            event.endDate = end
            event.location = command.args[4]
            event.notes = command.args[5]
            for value in command.args.dropFirst(6).prefix(3) where !value.isEmpty {
                if let d = date(value) { event.addAlarm(EKAlarm(absoluteDate: d)) }
            }
            if command.args.count > 9, !command.args[9].isEmpty {
                event.url = URL(string: command.args[9])
            }
            do {
                try store.save(event, span: .thisEvent, commit: true)
                return CalendarResult(id: command.id, ok: true, output: event.eventIdentifier ?? "", error: nil)
            } catch {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(format: String(localized: "写入日历失败：%@"), error.localizedDescription))
            }

        case "delete":
            guard let uid = command.args.first,
                  let event = store.event(withIdentifier: uid) else {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(localized: "找不到日程"))
            }
            do {
                try store.remove(event, span: .thisEvent, commit: true)
                return CalendarResult(id: command.id, ok: true, output: uid, error: nil)
            } catch {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(format: String(localized: "删除日历失败：%@"), error.localizedDescription))
            }

        case "update":
            // args: [calendar, uid, title, notes, url?] (the calendar is
            // implicit because course events only live in 课程与考试).
            guard command.args.count >= 4,
                  let event = store.event(withIdentifier: command.args[1]) else {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(localized: "找不到日程"))
            }
            event.title = command.args[2]
            event.notes = command.args[3]
            if command.args.count > 4, !command.args[4].isEmpty {
                event.url = URL(string: command.args[4])
            }
            do {
                try store.save(event, span: .thisEvent, commit: true)
                return CalendarResult(id: command.id, ok: true, output: event.eventIdentifier ?? "", error: nil)
            } catch {
                return CalendarResult(id: command.id, ok: false, output: "", error: String(format: String(localized: "更新日历失败：%@"), error.localizedDescription))
            }

        default:
            return CalendarResult(id: command.id, ok: false, output: "", error: String(format: String(localized: "未知操作：%@"), command.op))
        }
    }

    private func date(_ value: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: value)
    }

    private func format(_ value: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.string(from: value)
    }
}
