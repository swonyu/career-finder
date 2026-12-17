import XCTest
@testable import CareerFinder

@MainActor
final class PublicSourceTests: XCTestCase {
    func testReservedOriginHasNoLivePages() {
        XCTAssertTrue(MobileApplicationPolicy.isPlaceholder(URL(string: "https://CAREER-FINDER.example:443/api")))
        XCTAssertTrue(MobileApplicationPolicy.isPlaceholder(URL(string: "https://career-finder.example./")))
        XCTAssertFalse(MobileApplicationPolicy.isPlaceholder(URL(string: "https://jobs.example.org")))
        XCTAssertNil(MobileApplicationPolicy.serviceURL("http://jobs.example.org"))
        XCTAssertNil(MobileApplicationPolicy.serviceURL("https://jobs.example.org/api"))
        XCTAssertEqual(MobileApplicationPolicy.serviceURL("https://JOBS.example.org:443/")?.absoluteString,
                       "https://jobs.example.org")
    }

    func testNoBundledProfileOrJobHistory() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "CareerResearch", withExtension: "json"))
        let seed = try JSONDecoder().decode(CareerResearch.self, from: Data(contentsOf: url))
        XCTAssertTrue(seed.jobs.isEmpty)
        XCTAssertTrue(seed.legacyJobs?.isEmpty ?? true)
        XCTAssertTrue(seed.profile.name.isEmpty)
        XCTAssertTrue(seed.profile.organization.isEmpty)
        XCTAssertTrue(seed.profile.facts.isEmpty)
    }

    func testScanPagesMustHaveUsableBounds() {
        XCTAssertNil(CVProfileReader.scanRenderLongEdge(.zero))
        XCTAssertNil(CVProfileReader.scanRenderLongEdge(CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 2)))
        XCTAssertEqual(CVProfileReader.scanRenderLongEdge(CGRect(x: 0, y: 0, width: 200, height: 320)), 320)
        XCTAssertEqual(MobileApplicationPolicy.profileListItems("Swift، Kotlin, , SQLite"), ["Swift", "Kotlin", "SQLite"])
    }
}
