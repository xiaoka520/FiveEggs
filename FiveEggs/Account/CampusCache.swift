import CryptoKit
import Foundation

struct CampusCache {
    let studentID: String
    var root: URL = URL.applicationSupportDirectory.appending(path: "CampusCache-v1", directoryHint: .isDirectory)

    static let didWrite = Notification.Name("CampusCache.didWrite")
    private(set) static var generation = 0

    private var accountDirectory: URL {
        root.appending(path: digest(Data(studentID.utf8)), directoryHint: .isDirectory)
    }

    var latestWriteDate: Date? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey]
        guard let files = FileManager.default.enumerator(
            at: accountDirectory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return nil }

        return files.compactMap { entry -> Date? in
            guard let file = entry as? URL, file.pathExtension == "cache",
                  let values = try? file.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { return nil }
            return values.contentModificationDate
        }.max()
    }

    func clear() throws {
        do {
            try FileManager.default.removeItem(at: accountDirectory)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // An account without a cache is already clear.
        }
        Self.generation += 1
    }

    func read<Value: Decodable, Query: Encodable>(_ type: Value.Type, key: String, query: Query) -> Value? {
        guard let file = try? location(key: key, query: query),
              let ciphertext = try? Data(contentsOf: file),
              let data = try? AccountDataVault.open(ciphertext, authenticating: identity(for: file)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    func modificationDate<Query: Encodable>(key: String, query: Query) -> Date? {
        guard let file = try? location(key: key, query: query) else { return nil }
        return (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    // MARK: - 跨设备迁移
    //
    // 本机缓存用设备绑定的密钥加密，密文不能直接搬到另一台设备。导出时解密成明文 JSON，
    // 以「相对路径 → 明文」打包；导入端再用本机密钥重新加密落到同样的相对路径。

    struct Export: Codable, Equatable {
        var entries: [String: Data]
        var exportedAt: Date
    }

    func exportForSync() -> Export? {
        let keys: Set<URLResourceKey> = [.isRegularFileKey]
        guard let files = FileManager.default.enumerator(
            at: accountDirectory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]
        ) else { return nil }
        var entries: [String: Data] = [:]
        for case let file as URL in files {
            guard (try? file.resourceValues(forKeys: keys).isRegularFile) == true, file.pathExtension == "cache",
                  let ciphertext = try? Data(contentsOf: file),
                  let plaintext = try? AccountDataVault.open(ciphertext, authenticating: identity(for: file)) else { continue }
            let relative = file.path.replacingOccurrences(of: accountDirectory.path + "/", with: "")
            entries[relative] = plaintext
        }
        return entries.isEmpty ? nil : Export(entries: entries, exportedAt: .now)
    }

    /// 只补本机没有的条目，不覆盖本地已有的更新缓存。
    func importFromSync(_ export: Export) {
        for (relative, plaintext) in export.entries {
            guard !relative.contains(".."), !relative.hasPrefix("/") else { continue }
            let file = accountDirectory.appending(path: relative)
            guard !FileManager.default.fileExists(atPath: file.path) else { continue }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                let ciphertext = try AccountDataVault.seal(plaintext, authenticating: identity(for: file))
                try ciphertext.write(to: file, options: .atomic)
            } catch {
                // 迁移是尽力而为；失败的条目会由下次正常请求补上。
            }
        }
    }

    func write<Value: Encodable, Query: Encodable>(
        _ value: Value, key: String, query: Query, modifiedAt: Date? = nil
    ) {
        do {
            let plaintext = try JSONEncoder().encode(value)
            guard plaintext.count <= 8 * 1024 * 1024 else { return }
            let file = try location(key: key, query: query)
            let directory = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var cacheRoot = root
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try? cacheRoot.setResourceValues(attributes)
            let ciphertext = try AccountDataVault.seal(plaintext, authenticating: identity(for: file))
            try ciphertext.write(to: file, options: .atomic)
            if let modifiedAt {
                try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: file.path)
            }
            prune(directory, keeping: file)
            NotificationCenter.default.post(name: Self.didWrite, object: studentID)
        } catch {
            // Cache writes are best effort. The caller can still display the fetched result.
        }
    }

    private func location<Query: Encodable>(key: String, query: Query) throws -> URL {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return accountDirectory
            .appending(path: digest(Data(key.utf8)), directoryHint: .isDirectory)
            .appending(path: digest(try encoder.encode(query))).appendingPathExtension("cache")
    }

    private func identity(for file: URL) -> Data {
        let namespace = file.deletingLastPathComponent().lastPathComponent
        return Data("campus-cache-v1:\(studentID):\(namespace):\(file.lastPathComponent)".utf8)
    }

    private func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func prune(_ directory: URL, keeping current: URL) {
        let key = URLResourceKey.contentModificationDateKey
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [key], options: .skipsHiddenFiles
        ) else { return }
        let olderFiles = files.filter { $0 != current && $0.pathExtension == "cache" }
            .map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
        for (file, _) in olderFiles.dropFirst(23) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
