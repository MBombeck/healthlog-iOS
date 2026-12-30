#if canImport(UIKit)
    @testable import HealthLog
    import Testing
    import UIKit

    /// UIKit does not promise the main thread for the share sheet's handler. A
    /// block that belonged to the main actor would trap here and take the test
    /// host with it.
    @Suite("Record share sheet, handler off the main thread")
    struct RecordShareSheetCallbackTests {
        @Test("the handler runs on a background thread and reports back on the main one")
        func offMain() async {
            let onMain = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                Task.detached {
                    let handler = RecordShareSheet.completionHandler {
                        continuation.resume(returning: Thread.isMainThread)
                    }
                    handler(nil, true, nil, nil)
                }
            }
            #expect(onMain)
        }
    }
#endif
