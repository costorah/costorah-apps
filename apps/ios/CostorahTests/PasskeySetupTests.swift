import AuthenticationServices
import XCTest

final class PasskeySetupTests: XCTestCase {
    private func file(_ status: Int?, _ body: String = "") -> AssociationFile {
        AssociationFile.read(status: status, body: Data(body.utf8), bundleId: "com.costorah.phone")
    }

    func testReadsTheAssociationFile() {
        XCTAssertEqual(file(404), .missing)
        XCTAssertEqual(file(nil), .unreadable)
        XCTAssertEqual(file(503), .unreadable)
        XCTAssertEqual(file(403), .unreadable)
        XCTAssertEqual(file(200, #"{"webcredentials":{"apps":["TEAM123456.com.costorah.phone"]}}"#), .namesThisApp)
        XCTAssertEqual(file(200, #"{"webcredentials":{"apps":["TEAM123456.com.costorah.phone.other"]}}"#), .otherApps)
        XCTAssertEqual(file(200, #"{"applinks":{}}"#), .otherApps)
        XCTAssertEqual(file(200, "<html>"), .otherApps)
    }

    func testALinkedHostIsNeverHeldBack() {
        for f in [AssociationFile.missing, .otherApps, .namesThisApp, .unreadable] {
            XCTAssertNil(passkeyProblem(link: .linked, file: f, host: "cloud.test"))
        }
    }

    func testARefusalAboutTheHostIsAlwaysAProblem() {
        for f in [AssociationFile.missing, .otherApps, .namesThisApp, .unreadable] {
            XCTAssertTrue(passkeyProblem(link: .refused(namesHost: true), file: f, host: "cloud.test")?.contains("cloud.test") == true)
        }
    }

    func testAnotherRefusalNeedsProofFromTheFile() {
        let refused = PasskeyLink.refused(namesHost: false)
        XCTAssertNil(passkeyProblem(link: refused, file: .namesThisApp, host: "cloud.test"))
        XCTAssertNil(passkeyProblem(link: refused, file: .unreadable, host: "cloud.test"))
        XCTAssertNotNil(passkeyProblem(link: refused, file: .missing, host: "cloud.test"))
        XCTAssertNotNil(passkeyProblem(link: refused, file: .otherApps, host: "cloud.test"))
    }

    func testErrorsFromThePasskeySheet() {
        func error(_ code: Int, _ reason: String = "") -> CloudError {
            passkeyError(NSError(domain: ASAuthorizationError.errorDomain, code: code, userInfo: [NSLocalizedFailureReasonErrorKey: reason]), host: "cloud.test")
        }
        guard case .cancelled = error(1001) else { return XCTFail() }
        guard case .alreadyHasPasskey = error(1006) else { return XCTFail() }
        guard case .passkeyFailed(_, true) = error(1004, "Application is not associated with domain cloud.test") else { return XCTFail() }
        guard case .passkeyFailed(_, false) = error(1004, "Please try again in a few seconds") else { return XCTFail() }
    }
}
