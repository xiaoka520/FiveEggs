import CoreSpotlight
import Foundation
import OSLog
import UniformTypeIdentifiers

/// Only public tool names and aliases belong in the system index.
@MainActor
enum CampusSpotlight {
    static let domain = "top.listfx.FiveEggs.tools"
    private static var indexing = false
    private static var indexed: [CampusTool]?
    private static var evaluationOpen = false

    static var tools: [CampusTool] {
        CampusTool.available(signedIn: true, demo: false).filter { $0 != .evaluation || evaluationOpen }
    }

    static func identifier(_ tool: CampusTool) -> String {
        "\(domain).\(tool.rawValue)"
    }

    static func item(_ tool: CampusTool) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .item)
        let title = String(localized: tool.title)
        let aliases = tool.aliases.map { String(localized: $0) }
        attributes.title = title
        attributes.displayName = title
        attributes.alternateNames = aliases
        attributes.contentDescription = String(localized: tool.category.title)
        attributes.keywords = [title] + aliases + ["五颗蛋", "FiveEggs"]
        let result = CSSearchableItem(uniqueIdentifier: identifier(tool), domainIdentifier: domain,
                                      attributeSet: attributes)
        result.expirationDate = .distantFuture
        return result
    }

    static func tool(for activity: NSUserActivity) -> CampusTool? {
        guard activity.activityType == CSSearchableItemActionType,
              let id = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        return tools.first { identifier($0) == id }
    }

    static func indexIfNeeded(evaluationOpen: Bool) async {
        self.evaluationOpen = evaluationOpen
        guard indexed != tools, !indexing, CSSearchableIndex.isIndexingAvailable() else { return }
        indexing = true
        defer { indexing = false }
        let index = CSSearchableIndex.default()
        while indexed != tools {
            let visible = tools
            let hidden = CampusTool.allCases.filter { !visible.contains($0) }.map { identifier($0) }
            do {
                if !hidden.isEmpty { try await index.deleteSearchableItems(withIdentifiers: hidden) }
                try await index.indexSearchableItems(visible.map { item($0) })
                indexed = visible
            } catch {
                Logger(subsystem: "top.listfx.FiveEggs", category: "Spotlight")
                    .error("Tool indexing failed: \((error as NSError).code)")
                return
            }
        }
    }
}
