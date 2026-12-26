import CryptoKit
import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

@MainActor
struct CloudTimetableSyncTests {
    @Test func keepsEachTermsNewestScheduleAndPreservesCourseDeletion() {
        let first = AcademicTerm(id: "first", name: "First")
        let second = AcademicTerm(id: "second", name: "Second")
        let course = CourseMeeting(name: "Lab", weekday: .monday, weeks: [1], sections: [1])
        let older = Date(timeIntervalSinceReferenceDate: 1)
        let newer = Date(timeIntervalSinceReferenceDate: 2)
        let firstSchedule = CloudTimetable.Schedule(timetable: Timetable(term: first, meetings: [course]), calendar: nil)
        let secondSchedule = CloudTimetable.Schedule(timetable: Timetable(term: second, meetings: [course]), calendar: nil)
        let local = CloudTimetable(
            schedules: [first.id: .init(value: firstSchedule, modifiedAt: newer)],
            customCourses: [first.id: .init(value: [], modifiedAt: newer)]
        )
        let cloud = CloudTimetable(
            schedules: [
                first.id: .init(value: .init(timetable: Timetable(term: first, meetings: []), calendar: nil), modifiedAt: older),
                second.id: .init(value: secondSchedule, modifiedAt: older)
            ],
            customCourses: [first.id: .init(value: [course], modifiedAt: older)]
        )

        let result = local.merging(cloud: cloud)
        #expect(result.schedules[first.id]?.value == firstSchedule)
        #expect(result.schedules[second.id]?.value == secondSchedule)
        #expect(result.customCourses[first.id]?.value == [])
        #expect(result.merging(cloud: result) == result)
    }

    @Test func combinesLegacyCustomCoursesWithoutAddingADuplicateOnRetry() {
        let lab = CourseMeeting(name: "Lab", weekday: .monday, weeks: [1], sections: [1])
        let lecture = CourseMeeting(name: "Lecture", weekday: .tuesday, weeks: [1], sections: [1])
        let local = CloudTimetable(customCourses: ["term": .init(value: [lab, lecture], modifiedAt: .distantPast)])
        let cloud = CloudTimetable(customCourses: ["term": .init(value: [lab], modifiedAt: .distantPast)])

        let result = local.merging(cloud: cloud)
        #expect(result.customCourses["term"]?.value == [lab, lecture])
        #expect(local.merging(cloud: result) == result)
    }

    @Test func cloudSnapshotWithoutCachedTermsStillKeepsCustomCourses() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CloudTimetableSyncTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        // A fresh ID per run: custom courses persist in UserDefaults, so a fixed ID would make
        // the second run append to the first run's course instead of starting empty.
        let cache = CampusCache(studentID: "custom-courses-\(UUID().uuidString)", root: root)
        let model = TimetableModel(
            fetchTerms: { AcademicTermList(terms: [], selectedTermID: nil) },
            fetchTimetable: { _ in throw CancellationError() },
            fetchCalendar: { throw CancellationError() },
            cache: cache
        )
        let course = CourseMeeting(name: "Custom", weekday: .monday, weeks: [1], sections: [1])
        try model.addCustomCourse(course, termID: "term")
        let snapshot = await model.cloudSnapshot()
        #expect(model.customCourseSnapshot()["term"]?.values.compactMap(\.meeting) == [course])
        #expect(snapshot.terms == nil)
    }

    @Test func twoOfflineCacheClearsAllocateDistinctEpochsAndRetryIdempotently() throws {
        let first = UUID()
        let second = UUID()
        var cloud = CloudTimetable(terms: .init(value: AcademicTermList(terms: [], selectedTermID: nil), modifiedAt: .now))
        try cloud.applyCacheClear(first, localEpoch: 0)
        #expect(cloud.cacheEpoch == 1)
        #expect(cloud.terms == nil)
        cloud.terms = .init(value: AcademicTermList(terms: [], selectedTermID: nil), modifiedAt: .now)
        try cloud.applyCacheClear(second, localEpoch: 0)
        #expect(cloud.cacheEpoch == 2)
        #expect(cloud.terms == nil)
        try cloud.applyCacheClear(first, localEpoch: 0)
        #expect(cloud.cacheEpoch == 2)
    }

    @Test func preferenceFieldsAndCourseEditsMergeIndependently() {
        let before = Date(timeIntervalSinceReferenceDate: 100)
        let after = before.addingTimeInterval(60)
        var local = CloudPreferences.Fields()
        local.values = ["theme": .init(value: "dark", modifiedAt: after), "palette": .init(value: "a", modifiedAt: before)]
        var remote = CloudPreferences.Fields()
        remote.values = ["theme": .init(value: "light", modifiedAt: before), "palette": .init(value: "b", modifiedAt: after)]
        #expect(local.merging(remote).values.mapValues(\.value) == ["theme": "dark", "palette": "b"])
        #expect(local.merging(remote) == remote.merging(local))

        let course = CourseMeeting(name: "Lab", weekday: .monday, weeks: [1], sections: [1])
        let localCourses: CloudTimetable.CustomCourses = ["term": [
            "a": .init(meeting: nil, position: 0, modifiedAt: after),
            "b": .init(meeting: course, position: 1, modifiedAt: before)
        ]]
        let remoteCourses: CloudTimetable.CustomCourses = ["term": [
            "a": .init(meeting: course, position: 0, modifiedAt: before),
            "c": .init(meeting: course, position: 1, modifiedAt: after)
        ]]
        let merged = CloudTimetable.mergeCourses(localCourses, remoteCourses)
        #expect(merged["term"]?["a"]?.meeting == nil)
        #expect(merged["term"]?["b"]?.meeting == course)
        #expect(merged["term"]?["c"]?.meeting == course)
        #expect(merged == CloudTimetable.mergeCourses(remoteCourses, localCourses))
    }

    @Test func concurrentTimetableLoadsOnlyStartOneRequest() async {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let cache = CampusCache(studentID: "overlapping-loads", root: root)
        var calls = 0
        let model = TimetableModel(
            fetchTerms: {
                calls += 1
                try await Task.sleep(for: .milliseconds(25))
                return AcademicTermList(terms: [], selectedTermID: nil)
            },
            fetchTimetable: { _ in throw CancellationError() },
            fetchCalendar: { throw CancellationError() },
            cache: cache
        )
        async let first: Void = model.load(refresh: true)
        async let second: Void = model.load(refresh: true)
        _ = await (first, second)
        #expect(calls == 1)
    }

    @Test func laundryMergesCredentialAndPreferencesSeparately() throws {
        let old = Date(timeIntervalSinceReferenceDate: 100)
        let middle = old.addingTimeInterval(10)
        let newer = old.addingTimeInterval(20)
        let local = CloudLaundry(encryptedCredential: Data([1]), credentialModifiedAt: middle,
                                 preferences: Data([2]), preferencesModifiedAt: old)
        let remote = CloudLaundry(encryptedCredential: Data([3]), credentialModifiedAt: old,
                                  preferences: Data([4]), preferencesModifiedAt: newer)
        let merged = try #require(CloudLaundry.merge(.init(value: local, modifiedAt: middle),
                                                     .init(value: remote, modifiedAt: newer)))
        #expect(merged.value.encryptedCredential == local.encryptedCredential)
        #expect(merged.value.preferences == remote.preferences)
        #expect(merged.value.credentialModifiedAt == middle)
        #expect(merged.value.preferencesModifiedAt == newer)
    }

    @Test func laundrySignOutSurvivesSyncWithOldCredentialsAndAllowsNewSignIn() async throws {
        let old = Date(timeIntervalSinceReferenceDate: 100)
        let signedOutAt = old.addingTimeInterval(10)
        let newSignIn = signedOutAt.addingTimeInterval(10)
        let oldCredential = CloudLaundry(encryptedCredential: Data([1]), credentialModifiedAt: old)
        let version = try await CloudPayloadCrypto.localLaundry(
            nil as LaundryCredential?, credentialModifiedAt: signedOutAt, preferences: nil, preferencesModifiedAt: .distantPast, key: nil
        )
        let signOut = try #require(version)
        let merged = try #require(CloudLaundry.merge(signOut, .init(value: oldCredential, modifiedAt: old)))
        #expect(merged.value.signedOut == true)
        #expect(merged.value.encryptedCredential == nil)
        #expect(CloudLaundry.merge(.init(value: oldCredential, modifiedAt: old), merged) == merged)
        let newCredential = CloudLaundry(encryptedCredential: Data([2]), credentialKeyID: UUID(),
                                         credentialModifiedAt: newSignIn)
        let resumed = CloudLaundry.merge(merged, .init(value: newCredential, modifiedAt: newSignIn))
        #expect(resumed?.value == newCredential)
    }

    @Test func laundryCryptoCanSyncPreferencesWithoutACredential() async throws {
        let preferences = Data(#"{"followed":["machine-1"]}"#.utf8)
        let version = try await CloudPayloadCrypto.localLaundry(
            nil as LaundryCredential?, preferences: preferences,
            preferencesModifiedAt: Date(timeIntervalSinceReferenceDate: 5), key: nil
        )
        #expect(version?.value.encryptedCredential == nil)
        #expect(version?.value.preferences == preferences)
    }

    @Test func syncedLaundryCredentialRequiresItsRandomKey() async throws {
        let fixture = Data(#"{"userID":"test-user","firstVerifiedAt":1,"lastVerifiedAt":1,"token":"fixture"}"#.utf8)
        let credential = try JSONDecoder().decode(LaundryCredential.self, from: fixture)
        let key = SymmetricKey(size: .bits256)
        let keyID = UUID()
        let version = try await CloudPayloadCrypto.localLaundry(
            credential, preferences: nil, preferencesModifiedAt: .distantPast, key: key, keyID: keyID
        )
        let cloud = try #require(version).value
        #expect(cloud.credentialKeyID == keyID)
        let opened = try await CloudPayloadCrypto.openLaundry(cloud, key: key)
        #expect(opened?.userID == credential.userID)
        await #expect(throws: (any Error).self) {
            _ = try await CloudPayloadCrypto.openLaundry(cloud, key: SymmetricKey(size: .bits256))
        }
        await #expect(throws: CloudLaundryKeyStore.KeyUnavailable.self) {
            _ = try await CloudPayloadCrypto.localLaundry(
                credential, preferences: nil, preferencesModifiedAt: .distantPast, key: nil
            )
        }
    }
}
