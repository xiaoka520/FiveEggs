import Foundation

/// 需要整块收起的功能集中放在这里，过审或合规原因临时下线时只改这一处
enum CampusFeatures {
    /// 学校通知（抓取并展示学校官网通知公告）。
    static let schoolNotices = true

    /// 校车时刻（从学校门户读取班次）。
    static let campusShuttle = true
}
