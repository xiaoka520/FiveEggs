import Foundation

/// 需要整块收起的功能集中放在这里，过审或合规原因临时下线时只改这一处
enum CampusFeatures {
    /// 学校通知（抓取并展示学校官网通知公告）。
    /// 暂时下线以降低 App Store 审核风险：代码保留在 `NoticesTool`，
    /// 审核通过后改回 `true` 即可恢复入口。
    static let schoolNotices = false

    /// 校车时刻（从学校门户抓取班次表并展示）。
    /// 和学校通知一样暂时下线，代码保留在 `ShuttleTool`，改回 `true` 即可恢复。
    static let campusShuttle = false
}
