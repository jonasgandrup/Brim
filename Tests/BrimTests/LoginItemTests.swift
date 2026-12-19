import Testing
import os
@testable import Brim

@Test @MainActor func loginReadsShareWorkAcrossWindowCreationAndActivation() async {
    let calls = OSAllocatedUnfairLock(initialState: 0)
    let login = LoginItem {
        calls.withLock { $0 += 1 }
        return .init(enabled: true, requiresApproval: false)
    }
    #expect(login.status == nil)
    login.refresh()
    login.refresh()
    await login.waitForInitialStatus()
    #expect(calls.withLock { $0 } == 1)
    #expect(login.status?.enabled == true)
    #expect(login.message == nil)
}

@Test @MainActor func loginApprovalIsDistinctFromAnEnabledLoginItem() async {
    let login = LoginItem { .init(enabled: false, requiresApproval: true) }
    login.refresh()
    await login.waitForInitialStatus()
    #expect(login.status?.enabled == false)
    #expect(login.message != nil)
}
