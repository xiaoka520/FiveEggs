#!/bin/bash
# Offline fixtures only. A phone run never selects real-account UI flows.
set -euo pipefail
cd "$(dirname "$0")/.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
case "${1:-}" in
    macOS)
        destination=platform=macOS
        target=FiveEggsTests
        cases=(
            'AcademicCalendarTests/gapsDoNotBecomeClassTimeOrLoseTeachers()'
            'AcademicCalendarTests/sameTitleKeepsDifferentClassroomsAndPeriods()'
            'TermSelectionTests/onlyConfirmedPassesEarnCredits()'
            'CustomExamTests/examUsesEditedIntervalAndShanghaiMidnight()'
            'CampusCacheTests/expiredToolDataSurvivesOfflineReopen()'
            'CampusCacheTests/legacyCloudExportOnlyFillsMissingEntries()'
            'CloudTimetableSyncTests/combinesLegacyCustomCoursesWithoutAddingADuplicateOnRetry()'
            'CloudRecordStoreTests/customExamsMigrateMergeAndStayDeleted()'
            'CampusAuthenticationTests/maintenanceErrorIsPassedThroughWithoutRenewing()'
            'CampusSSOTests/reconnectCannotSubmitOrConsumeLoginBudget()'
            'CampusSSOTests/accountSwitchDiscardsAResultThatArrivesAfterClose()'
            'CardServiceTests/transactionPageIdentityAndIncomingAdjustments()'
            'ZhihuishuTests/partialRefreshKeepsOnlyMissingLists()'
            'UJingSessionTests/lostResponseAndParallelCheckoutNeverReplayPayment()'
            'SessionServiceTests/sharedReadCancelsOnlyAfterLastSubscriberLeaves()'
            'SessionServiceTests/cancellationAndCloseResumeEachWaiterOnce()'
            'SessionServiceTests/manualRefreshPromotesSharedReadWithoutRestarting()'
            'SessionServiceTests/readReportExcludesUntrustedContext()'
        ) ;;
    ?*)
        [[ "$1" =~ ^[0-9A-Fa-f-]+$ ]] || exit 2
        destination=platform=iOS,id=$1
        target=FiveEggsUITests/FiveEggsUITests
        cases=(testOfflineCompactLogin testOfflineAcademicStates testOfflineTimetableConflict
               testOfflineTimetableLayout testOfflineLargeSchedule testOfflineQueryTimeout
               testOfflineReconnect testOfflineExamTiming testOfflineGradeScroll testOfflineTaskBoundary) ;;
    *) echo "Usage: $0 macOS|iPhone-UDID" >&2; exit 2 ;;
esac
args=()
for test in "${cases[@]}"; do args+=("-only-testing:$target/$test"); done
result=$(mktemp -d "${TMPDIR:-/tmp}/FiveEggs-smoke.XXXXXX")/Smoke.xcresult
echo "Results: $result"
xcodebuild -scheme FiveEggs -configuration Debug -disableAutomaticPackageResolution \
    -destination "$destination" -parallel-testing-enabled NO -resultBundlePath "$result" "${args[@]}" test
xcrun xcresulttool get test-results summary --path "$result" | python3 -c '
import json,sys
s=json.load(sys.stdin)
if s["passedTests"] != int(sys.argv[1]) or s["failedTests"]:
    sys.exit("Expected %s passing tests, got %s" % (sys.argv[1], s["passedTests"]))
' "${#cases[@]}"
