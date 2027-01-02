import CoreSpotlight
import Foundation
import Testing
@testable import FiveEggs

@MainActor
struct SpotlightTests {
    @Test func everyToolRoundTripsWithoutAnAccount() {
        let tools = CampusSpotlight.tools
        #expect(!tools.isEmpty)
        for tool in tools {
            let item = CampusSpotlight.item(tool)
            let activity = NSUserActivity(activityType: CSSearchableItemActionType)
            activity.userInfo = [CSSearchableItemActivityIdentifier: item.uniqueIdentifier]
            #expect(CampusSpotlight.tool(for: activity) == tool)
            #expect(item.attributeSet.title == String(localized: tool.title))
            #expect(item.attributeSet.contentDescription == String(localized: tool.category.title))
            #expect(item.domainIdentifier == CampusSpotlight.domain)
        }
    }

    @Test func ptaAndAliases() {
        let exams = CampusSpotlight.item(.exams).attributeSet
        #expect(exams.displayName == String(localized: "考试安排"))
        #expect(exams.alternateNames?.contains(String(localized: "考试")) == true)
        #expect(exams.keywords?.contains(String(localized: "考试")) == true)
        #expect(exams.keywords?.contains(String(localized: "考场")) == true)
        #expect(CampusSpotlight.item(.shuttle).attributeSet.keywords?.contains(String(localized: "班车")) == true)
        let item = CampusSpotlight.item(.pta)
        #expect(item.attributeSet.title == "PTA")
        #expect(item.attributeSet.keywords?.contains("拼题A") == true)
        #expect(CampusSpotlight.item(.grades).attributeSet.keywords?.contains(String(localized: "查成绩")) == true)
    }

    @Test func ignoresOtherActivitiesAndUnknownIdentifiers() {
        let activity = NSUserActivity(activityType: CSSearchableItemActionType)
        #expect(CampusSpotlight.tool(for: activity) == nil)
        for id in ["grades", "other.grades", CampusSpotlight.domain + ".unknown"] {
            activity.userInfo = [CSSearchableItemActivityIdentifier: id]
            #expect(CampusSpotlight.tool(for: activity) == nil)
        }
        let other = NSUserActivity(activityType: "other")
        other.userInfo = [CSSearchableItemActivityIdentifier: CampusSpotlight.identifier(.grades)]
        #expect(CampusSpotlight.tool(for: other) == nil)
    }
}
