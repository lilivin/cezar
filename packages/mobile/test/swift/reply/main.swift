// Runs the reply-from-notification classes on macOS (spec 2026-12-25-phone-reply-from-notification):
// `latest` to content, the fallback, the category, reply routing, drafts. No Xcode, no XCTest.
import Foundation

phoneLatestTest()
latestFetchTest()
replyCategoryTest()
replySenderTest()
replyDraftsTest()
replyDeliveryTest()
deviceBookPeerTest()
lockHoldsReplyTest()

print("\(checks) checks, \(failures) failed")
exit(failures == 0 ? 0 : 1)
