import Foundation
import Testing
@testable import FiveEggs

struct WatchClassCardTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test @MainActor func cardGrantRequiresMatchingAccountAndCurrentContext() throws {
        let saved = CampusCardCredential(account: "card-test", password: "private-fixture")
        let grant = saved.watchGrant(studentID: "A")
        let other = saved.watchGrant(studentID: "B")
        let content = WatchSnapshot.Content(campusStatus: .ready, schedule: nil, exams: nil,
                                            laundrySignedIn: false, washers: nil)
        let current = WatchSnapshot(cardAccess: grant, sentAt: start, content: content)
        let data = try JSONEncoder().encode(current)
        #expect(!String(decoding: data, as: UTF8.self).contains("private-fixture"))
        #expect(!String(decoding: data, as: UTF8.self).contains("card-test"))
        #expect(current.permitsCardRead(grant, pending: false, context: data, now: start))
        #expect(!current.permitsCardRead(other, pending: false, context: data, now: start))
        #expect(!current.permitsCardRead(grant, pending: true, context: data, now: start))
        #expect(!current.permitsCardRead(grant, pending: false, context: data, now: start.addingTimeInterval(86400)))
        let revoked = try JSONEncoder().encode(WatchSnapshot(sentAt: start, content: nil))
        #expect(!current.permitsCardRead(grant, pending: false, context: revoked, now: start))
    }

    @Test func directRefreshRequiresCurrentPhoneGrantAndManualRequest() throws {
        let binding = SchoolPasskey.watchFingerprint(studentID: "test", id: Data([1]))
        #expect(binding != SchoolPasskey.watchFingerprint(studentID: "other", id: Data([1])))
        #expect(binding != SchoolPasskey.watchFingerprint(studentID: "test", id: Data([2])))
        let grant = WatchSnapshot.AcademicAccess(binding: binding, campus: "qingshan", termID: nil,
                                                 customCourses: 0, customExams: 0)
        let content = WatchSnapshot.Content(campusStatus: .ready, schedule: nil, exams: nil,
                                            laundrySignedIn: false, washers: nil)
        let current = WatchSnapshot(academicAccess: grant, sentAt: start, content: content)
        let encoder = JSONEncoder()
        let context = try encoder.encode(current)
        let legacy = try encoder.encode(WatchSnapshot(sentAt: start, content: content))
        let revoked = try encoder.encode(WatchSnapshot(sentAt: start.addingTimeInterval(1), content: nil))
        #expect(current.directAccess(manual: true, reachable: false, pending: false, context: context, now: start) == grant)
        #expect(current.directAccess(manual: false, reachable: false, pending: false, context: context, now: start) == nil)
        #expect(current.directAccess(manual: true, reachable: true, pending: false, context: context, now: start) == nil)
        #expect(current.directAccess(manual: true, reachable: false, pending: true, context: context, now: start) == nil)
        #expect(current.directAccess(manual: true, reachable: false, pending: false, context: context,
                                     now: start.addingTimeInterval(86400)) == nil)
        for invalid in [nil, Data(), legacy, revoked] as [Data?] {
            #expect(current.directAccess(manual: true, reachable: false, pending: false, context: invalid, now: start) == nil)
        }
    }

    @Test func widgetSnapshotOmitsPrivateAndSignedOutFields() throws {
        let exam = WatchSnapshot.Exam(name: "高数", time: nil, start: start, end: nil,
                                      location: "302", campus: nil, seat: "private-seat")
        let washer = WatchSnapshot.Washer(name: "private-washer", location: nil, estimatedEnd: start)
        let content = WatchSnapshot.Content(campusStatus: .ready, schedule: nil, exams: [exam],
                                            laundrySignedIn: false, washers: [washer])
        let data = CampusWidgetData(content)
        #expect(data.exams?.first?.location == "302")
        #expect(data.exams?.first?.seat == nil)
        #expect(data.washers == nil)
        let payload = String(decoding: try JSONEncoder().encode(data), as: UTF8.self)
        #expect(!payload.contains("private-"))
    }

    @Test func widgetRoutesArePublicAndRoundTrip() {
        for kind in CampusWidgetKind.allCases {
            #expect(CampusWidgetKind(url: kind.url) == kind)
            #expect(kind.url.query == nil)
        }
        #expect(CampusWidgetKind(url: URL(string: "fiveeggs-widget://unknown")!) == nil)
        #expect(CampusWidgetKind(url: URL(string: "https://timetable")!) == nil)
    }

    @Test func automaticallySuggestsOnlyWithinTwentyMinutesOfClass() {
        let course = CampusWidgetEvent(name: "英语", location: "教二楼 408", start: start, end: nil)
        let boundary = start.addingTimeInterval(-1200)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: boundary.addingTimeInterval(-1)) == nil)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: boundary) == course)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: start.addingTimeInterval(-1)) == course)
        #expect(CampusWidgetEvent.nextClass(in: [course], at: start) == nil)
    }

    @Test func shortBreakShowsNextRoomEvenBeforeCurrentClassEnds() {
        let current = CampusWidgetEvent(name: "英语", location: "教一楼 305",
                                        start: start.addingTimeInterval(-6000), end: start.addingTimeInterval(-600))
        let next = CampusWidgetEvent(name: "高数", location: "教二楼 408", start: start, end: nil)
        let later = CampusWidgetEvent(name: "物理", location: "教三楼 101",
                                      start: start.addingTimeInterval(180), end: nil)
        let card = CampusWidgetEvent.nextClass(in: [current, next, later], at: start.addingTimeInterval(-900))
        #expect(card?.name == "高数")
        #expect(card?.location == "教二楼 408")
    }

    @Test func doesNotInventTimeOrClassroom() {
        let unknown = CampusWidgetEvent(name: "待定", location: "教三楼", start: nil, end: nil)
        let online = CampusWidgetEvent(name: "网课", location: nil, start: start, end: nil)
        let now = start.addingTimeInterval(-300)
        #expect(CampusWidgetEvent.nextClass(in: [], at: now) == nil)
        #expect(CampusWidgetEvent.nextClass(in: [unknown], at: now) == nil)
        #expect(CampusWidgetEvent.nextClass(in: [unknown, online], at: now) == online)
    }
}
