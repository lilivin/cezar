// Runs the polling and watch classes on macOS (spec 2026-12-25-phone-reply-from-notification § 1b):
// inbox parsing and fetch, shown ids, a polling round, the watch protocol, bridge, drafts and words.
import Foundation

phoneInboxTest()
inboxFetchTest()
inboxShownTest()
inboxPollerTest()
watchMessageTest()
watchBridgeTest()
watchDraftsTest()
watchTextTest()
watchIgnoredTest()

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
