// RecentFilesStore.swift
// 最近開啟（Phase 8）：最近檔案（每台電腦）與最近主機，UserDefaults 保存。

import Foundation

struct RecentFile: Codable, Equatable, Identifiable {
    var hostId: String
    var path: String
    var name: String
    var id: String { hostId + "|" + path }
}

enum RecentFilesStore {
    private static let filesKey = "recent.files"
    private static let hostsKey = "recent.hosts"
    private static let limit = 20

    static func files(hostId: String? = nil) -> [RecentFile] {
        let all = loadFiles()
        return hostId.map { id in all.filter { $0.hostId == id } } ?? all
    }

    static func add(hostId: String, path: String, name: String) {
        var list = loadFiles().filter { !($0.hostId == hostId && $0.path == path) }
        list.insert(RecentFile(hostId: hostId, path: path, name: name), at: 0)
        if list.count > limit { list = Array(list.prefix(limit)) }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: filesKey)
        }
        addHost(hostId)
    }

    static func recentHostIds() -> [String] {
        UserDefaults.standard.stringArray(forKey: hostsKey) ?? []
    }

    static func addHost(_ hostId: String) {
        var list = recentHostIds().filter { $0 != hostId }
        list.insert(hostId, at: 0)
        UserDefaults.standard.set(Array(list.prefix(limit)), forKey: hostsKey)
    }

    private static func loadFiles() -> [RecentFile] {
        guard let data = UserDefaults.standard.data(forKey: filesKey) else { return [] }
        return (try? JSONDecoder().decode([RecentFile].self, from: data)) ?? []
    }
}
