// 自动化指令 · CacheCleaner

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

enum CacheCleaner {
    struct Result {
        var count: Int
        var bytes: Int64
    }

    static func clear() -> Result {
        let fm = FileManager.default
        var paths: [URL] = []
        let support = URL(fileURLWithPath: AppPaths.dataDirectory, isDirectory: true)
        for name in ["status.txt", "command.txt", "discussion.log", "daily.log", "notification.log", "schedule.log"] {
            paths.append(support.appendingPathComponent(name))
        }
        let logs = fm.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("AutomatedCommands.log")
        paths.append(logs)
        for cacheName in ["com.automationcommands.engine", "com.automationcommands.app"] {
            let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent(cacheName, isDirectory: true)
            if fm.fileExists(atPath: caches.path) { paths.append(caches) }
        }

        let tmp = fm.temporaryDirectory
        if let tmpItems = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            paths.append(contentsOf: tmpItems.filter {
                let n = $0.lastPathComponent
                return n.hasPrefix("al_") || n.hasPrefix("automated_commands_") || n.hasPrefix("windowstate_")
            })
        }

        var count = 0
        var bytes: Int64 = 0
        var seen = Set<String>()
        for url in paths {
            guard !seen.contains(url.path), fm.fileExists(atPath: url.path) else { continue }
            seen.insert(url.path)
            bytes += sizeOf(url)
            if (try? fm.removeItem(at: url)) != nil { count += 1 }
        }
        cleanRawChatArtifacts()
        URLCache.shared.removeAllCachedResponses()
        return Result(count: count, bytes: bytes)
    }

    static func cleanupAfterAutomation() {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        for name in ["com.automationcommands.engine", "com.automationcommands.app"] {
            try? fm.removeItem(at: caches.appendingPathComponent(name))
        }
        let support = URL(fileURLWithPath: AppPaths.dataDirectory, isDirectory: true)
        for name in ["discussion.log", "daily.log", "notification.log", "schedule.log"] {
            try? fm.removeItem(at: support.appendingPathComponent(name))
        }
        let tmp = fm.temporaryDirectory
        if let items = try? fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix("al_") || item.lastPathComponent.hasPrefix("windowstate_") {
                try? fm.removeItem(at: item)
            }
        }
        // Chat extraction artifacts are intentionally retained until the next
        // chat-schedule run; the AI lookup button may need the original files.
    }

    static func cleanRawChatArtifacts() {
        let fm = FileManager.default
        let chatlogs = URL(fileURLWithPath: AppPaths.dataDirectory + "/chatlogs", isDirectory: true)
        guard let runs = try? fm.contentsOfDirectory(at: chatlogs, includingPropertiesForKeys: nil) else { return }
        for run in runs where (try? run.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            guard let chats = try? fm.contentsOfDirectory(at: run, includingPropertiesForKeys: nil) else { continue }
            for app in chats {
                guard let dirs = try? fm.contentsOfDirectory(at: app, includingPropertiesForKeys: nil) else { continue }
                for chat in dirs {
                    try? fm.removeItem(at: chat.appendingPathComponent("scroll"))
                    try? fm.removeItem(at: chat.appendingPathComponent("shot.png"))
                    if let frames = try? fm.contentsOfDirectory(at: chat, includingPropertiesForKeys: nil) {
                        for f in frames where f.lastPathComponent.hasPrefix("frame_") { try? fm.removeItem(at: f) }
                    }
                }
                try? fm.removeItem(at: app.appendingPathComponent("window.png"))
                try? fm.removeItem(at: app.appendingPathComponent("window_ocr.json"))
            }
        }
        URLCache.shared.removeAllCachedResponses()
    }

    private static func sizeOf(_ url: URL) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        fm.fileExists(atPath: url.path, isDirectory: &isDir)
        if !isDir.boolValue {
            return Int64((try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0)
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) {
            for case let child as URL in enumerator {
                total += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return total
    }
}

// MARK: - App / window
