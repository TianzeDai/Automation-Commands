// 自动化指令 · ChatLogCleaner
// 清理聊天提取留下的原始聊天记录文件（记录文本、截图、导出报告等）。
// 只动 auto-command/data/chatlogs，不碰日历、日程报告或设置。

import Foundation

enum ChatLogCleaner {
    struct Result {
        var fileCount: Int = 0
        var byteCount: Int64 = 0
        var failedCount: Int = 0
    }

    static var rootURL: URL {
        URL(fileURLWithPath: AppPaths.dataDirectory + "/chatlogs", isDirectory: true)
    }

    /// 是否还有可供「整理写入的记录」单独读取的聊天文本。
    static func hasRecords(at root: URL = rootURL) -> Bool {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: root,
                                             includingPropertiesForKeys: [.isRegularFileKey],
                                             options: [.skipsHiddenFiles]) else { return false }
        for case let url as URL in enumerator {
            guard url.pathExtension.lowercased() == "txt",
                  url.lastPathComponent.lowercased().hasPrefix("transcript") else { continue }
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                return true
            }
        }
        return false
    }

    /// 删除 chatlogs 根目录下的全部内容（保留根目录本身）。
    @discardableResult
    static func clear(at root: URL = rootURL) -> Result {
        let fm = FileManager.default
        var result = Result()
        guard let children = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return result
        }
        for child in children {
            let (count, bytes) = fileTotals(at: child)
            result.fileCount += count
            result.byteCount += bytes
            do {
                try fm.removeItem(at: child)
            } catch {
                result.failedCount += 1
            }
        }
        return result
    }

    private static func fileTotals(at url: URL) -> (Int, Int64) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return (0, 0) }
        if !isDir.boolValue {
            let size = (try? fm.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
            return (1, size)
        }
        var count = 0
        var bytes: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) {
            for case let child as URL in enumerator {
                guard (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                count += 1
                bytes += Int64((try? child.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            }
        }
        return (count, bytes)
    }
}
