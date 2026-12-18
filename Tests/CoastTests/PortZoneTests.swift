import XCTest

@testable import Coast

final class PortZoneTests: XCTestCase {
  func testOfflineCoastsAndIslandGroups() {
    let ports = [
      (Point(-5.807, 35.789), "Africa/Casablanca"),
      (Point(-5.355, 36.143), "Europe/Gibraltar"),
      (Point(-5.31, 35.892), "Africa/Ceuta"),
      (Point(2.632, 39.562), "Europe/Madrid"),
      (Point(3.068, 36.774), "Africa/Algiers"),
      (Point(8.742, 41.917), "Europe/Paris"),
      (Point(9.521, 40.920), "Europe/Rome"),
      (Point(10.31, 36.805), "Africa/Tunis"),
      (Point(12.55, 35.5), "Europe/Rome"),
      (Point(13.18, 32.91), "Africa/Tripoli"),
      (Point(14.515, 35.894), "Europe/Malta"),
      (Point(16.442, 43.502), "Europe/Zagreb"),
      (Point(23.642, 37.937), "Europe/Athens"),
      (Point(27.29, 36.895), "Europe/Athens"),
      (Point(27.43, 37.035), "Europe/Istanbul"),
      (Point(28.976, 41.007), "Europe/Istanbul"),
      (Point(29.885, 31.193), "Africa/Cairo"),
      (Point(33.042, 34.665), "Asia/Nicosia"),
      (Point(33.94, 35.128), "Asia/Famagusta"),
      (Point(35.509, 33.904), "Asia/Beirut"),
    ]
    for (point, zone) in ports {
      XCTAssertEqual(PortZone.candidates(point), [zone], "\(point)")
    }
  }

  func testOpenSeaAndBorderRequireChoice() {
    XCTAssertTrue(PortZone.candidates(Point(17, 35)).isEmpty)
    XCTAssertTrue(PortZone.candidates(Point(29.30, 31.183)).isEmpty)
    XCTAssertTrue(PortZone.candidates(Point(.nan, 42)).isEmpty)
    XCTAssertEqual(
      PortZone.candidates(Point(-5.348, 36.155)), ["Europe/Gibraltar", "Europe/Madrid"])
  }

  func testSystemOverridesRemainAvailableOffline() {
    XCTAssertEqual(PortZone.search("  RómE "), ["Europe/Rome"])
    XCTAssertTrue(PortZone.search("new york").contains("America/New_York"))
    XCTAssertTrue(PortZone.search("").contains("Europe/Athens"))
  }
}
