import Foundation

/// 一次目录改名：把列表里 `fromPath` 前缀的项迁移到 `toPath`。
struct FolderMove {
    let fromPath: String
    let toPath: String
    /// 新目录在列表中的相对前缀（递归模式）；当前文件夹模式为空串。
    let displayPrefix: String
}

/// 一批 FSEvents 事件对应的列表变更。
struct FolderDiff {
    /// 新增或内容已变化的文件；同 URL 会覆盖旧项。
    var upserts: [ImageItem] = []
    /// 已删除或不再受支持的文件。
    var removals: Set<URL> = []
    /// 已消失的目录路径，用于按前缀清理其下所有项。
    var removedDirectoryPrefixes: [String] = []
    /// 目录改名，按前缀迁移已有项，不重新枚举。
    var moves: [FolderMove] = []
}
