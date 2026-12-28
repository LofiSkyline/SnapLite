import Foundation
import ScreenCaptureKit
import Testing
@testable import SnapLite

@Suite
@MainActor
struct ScreenCapturePermissionTests {
    @Test func existingGrantSkipsRequest() {
        var calls: [String] = []
        let allowed = ScreenCaptureService.checkAccess(
            preflight: {
                calls.append("check")
                return true
            },
            request: {
                calls.append("request")
                return false
            }
        )
        #expect(allowed)
        #expect(calls == ["check"])
    }

    @Test func grantFromRequestAllowsCurrentCapture() {
        var calls: [String] = []
        let allowed = ScreenCaptureService.checkAccess(
            preflight: {
                calls.append("check")
                return false
            },
            request: {
                calls.append("request")
                return true
            }
        )
        #expect(allowed)
        #expect(calls == ["check", "request"])
    }

    @Test func delayedGrantIsRecognizedOnRecheck() {
        var calls: [String] = []
        var granted = false
        let allowed = ScreenCaptureService.checkAccess(
            preflight: {
                calls.append("check")
                return granted
            },
            request: {
                calls.append("request")
                granted = true
                return false
            }
        )
        #expect(allowed)
        #expect(calls == ["check", "request", "check"])
    }

    @Test func denialStopsCaptureWithoutPromptingTwice() {
        var calls: [String] = []
        let allowed = ScreenCaptureService.checkAccess(
            preflight: {
                calls.append("check")
                return false
            },
            request: {
                calls.append("request")
                return false
            }
        )
        #expect(!allowed)
        #expect(calls == ["check", "request", "check"])
    }

    @Test func onlyScreenCaptureKitUserDeclinedMeansPermissionDenied() {
        let denied = NSError(domain: SCStreamErrorDomain, code: -3801)
        let failedToStart = NSError(domain: SCStreamErrorDomain, code: -3802)
        let missingEntitlements = NSError(domain: SCStreamErrorDomain, code: -3803)
        let unrelated = NSError(domain: NSCocoaErrorDomain, code: -3801)
        #expect(ScreenCaptureService.isPermissionError(denied))
        #expect(!ScreenCaptureService.isPermissionError(failedToStart))
        #expect(!ScreenCaptureService.isPermissionError(missingEntitlements))
        #expect(!ScreenCaptureService.isPermissionError(unrelated))
    }
}
