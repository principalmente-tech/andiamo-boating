import UIKit
import XCTest

final class AndiamoUITests: XCTestCase {
  @MainActor
  func testBusyCoastMatrix() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for strip in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", appearance, size, strip]
          app.launch()
          XCTAssertTrue(app.buttons["status"].waitForExistence(timeout: 10))
          XCTAssertTrue(app.buttons["status"].label.contains("Incomplete"))
          XCTAssertTrue(app.buttons["selected-feature"].exists)
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "\(strip) · \(appearance) · \(size)"
          image.lifetime = .keepAlways
          add(image)
          app.terminate()
        }
      }
    }
  }

  @MainActor
  func testOverlappingFeaturesAndReturn() {
    let app = XCUIApplication()
    app.launchArguments = ["--busy", "Day", "standard", "Collapsed", "--record"]
    app.launch()
    XCTAssertTrue(app.buttons["inspect-center"].waitForExistence(timeout: 10))
    app.buttons["inspect-center"].tap()
    XCTAssertTrue(app.buttons["candidate-light"].waitForExistence(timeout: 3))
    app.buttons["candidate-light"].tap()
    app.buttons["Collapsed"].tap()
    XCTAssertTrue(app.buttons["selected-feature"].label.contains("Fanale"))
    app.terminate()
    app.launchArguments = ["--busy", "Day", "standard", "Collapsed", "--reopen"]
    app.launch()
    XCTAssertTrue(app.buttons["selected-feature"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["selected-feature"].label.contains("Fanale"))
    app.buttons["selected-feature"].tap()
    XCTAssertTrue(app.staticTexts["Light colour · red"].exists)
  }

  @MainActor
  func testEmptyAndReversedFrame() {
    let app = XCUIApplication()
    app.launchArguments = ["--busy", "Night", "standard", "Collapsed"]
    app.launch()
    XCTAssertTrue(app.buttons["area"].waitForExistence(timeout: 10))
    app.buttons["area"].tap()
    app.buttons["set-corner"].tap()
    app.buttons["set-corner"].tap()
    XCTAssertFalse(app.buttons["download"].isEnabled)
    app.buttons["reset-B"].tap()
    app.buttons["north"].tap()
    app.buttons["west"].tap()
    app.buttons["set-corner"].tap()
    XCTAssertTrue(app.buttons["download"].isEnabled)
  }
}

extension AndiamoUITests {
  @MainActor
  func testSavedBesideInterruptedUpdate() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for strip in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", appearance, size, strip, "--update"]
          app.launch()
          XCTAssertTrue(app.staticTexts["saved-date"].waitForExistence(timeout: 10))
          XCTAssertTrue(app.staticTexts["transfer-state"].exists)
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "Saved and stopped · \(appearance) · \(size) · \(strip)"
          image.lifetime = .keepAlways
          add(image)
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testWarningMatrix() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for strip in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", appearance, size, strip, "--warnings"]
          app.launch()
          let status = app.buttons["status"]
          XCTAssertTrue(status.waitForExistence(timeout: 10))
          for text in [
            "Closure", "1 now · 3 upcoming", "Location uncertain", "Regional",
            "Coverage incomplete",
          ] {
            XCTAssertTrue(status.label.contains(text), status.label)
          }
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "Warnings · \(appearance) · \(size) · \(strip)"
          image.lifetime = .keepAlways
          add(image)
          app.terminate()
        }
      }
    }
  }

  @MainActor
  func testWarningOverlapAndReturn() {
    let app = XCUIApplication()
    app.launchArguments = ["--busy", "Day", "standard", "Collapsed", "--warning-overlap"]
    app.launch()
    XCTAssertTrue(app.buttons["inspect-center"].waitForExistence(timeout: 10))
    app.buttons["inspect-center"].tap()
    XCTAssertTrue(app.buttons["candidate-light"].waitForExistence(timeout: 3))
    XCTAssertTrue(app.buttons["candidate-pier"].exists)
    app.buttons["warning-closure"].tap()
    XCTAssertTrue(app.buttons["warning-back"].waitForExistence(timeout: 3))
    app.buttons["Full list"].tap()
    XCTAssertTrue(app.buttons["warning-back"].exists)
    app.buttons["warning-back"].tap()
    XCTAssertTrue(app.buttons["candidate-pier"].waitForExistence(timeout: 3))
    app.buttons["candidate-light"].tap()
    let before = app.descendants(matching: .any)["chart-canvas"].label
    app.buttons["status"].tap()
    app.buttons["warning-offscreen"].tap()
    XCTAssertNotEqual(before, app.descendants(matching: .any)["chart-canvas"].label)
    app.buttons["warning-back"].tap()
    XCTAssertEqual(before, app.descendants(matching: .any)["chart-canvas"].label)
    app.buttons["status"].tap()
    XCTAssertTrue(app.buttons["selected-feature"].label.contains("Fanale"))
  }
}

extension AndiamoUITests {
  @MainActor
  func testStationTideMatrix() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for strip in ["Collapsed", "Inspector", "Full list"] {
          for mode in ["--tide", "--tide-gap"] {
            let app = XCUIApplication()
            app.launchArguments = ["--busy", appearance, size, strip, mode]
            app.launch()
            let key = mode == "--tide" ? "tide-station" : "tide-gap"
            XCTAssertTrue(app.staticTexts[key].waitForExistence(timeout: 10))
            XCTAssertTrue(app.buttons["status"].exists)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "\(mode) · \(strip) · \(appearance) · \(size)"
            image.lifetime = .keepAlways
            add(image)
            app.terminate()
          }
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testWalkTwoPiers() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for level in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", appearance, size, level, "--leg"]
          app.launch()
          let first = app.buttons["first-block"]
          XCTAssertTrue(first.waitForExistence(timeout: 10))
          first.tap()
          let detail = app.staticTexts["issue-focus"]
          XCTAssertTrue(detail.waitForExistence(timeout: 5))
          let prior = detail.label
          app.buttons["Next"].tap()
          XCTAssertNotEqual(detail.label, prior)
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "Second pier · \(level) · \(appearance) · \(size)"
          image.lifetime = .keepAlways
          add(image)
          app.buttons["Previous"].tap()
          XCTAssertEqual(detail.label, prior)
          app.buttons["Back"].tap()
          XCTAssertTrue(app.buttons[level].isSelected)
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testCompareHeadland() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for level in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", appearance, size, level, "--suggest"]
          app.launch()
          let suggest = app.buttons["Suggest"]
          XCTAssertTrue(suggest.waitForExistence(timeout: 10))
          suggest.tap()
          let line = app.staticTexts["compared-line"]
          XCTAssertTrue(line.waitForExistence(timeout: 10))
          XCTAssertEqual(line.label, "Outward · Suggestion")
          for button in ["Draft", "Suggestion"] {
            app.buttons[button].tap()
            XCTAssertEqual(line.label, "Outward · " + button)
            XCTAssertTrue(app.buttons[level].isSelected)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "\(button) · \(level) · \(appearance) · \(size)"
            image.lifetime = .keepAlways
            add(image)
          }
          app.buttons["Use in draft"].tap()
          XCTAssertTrue(suggest.waitForExistence(timeout: 5))
          app.buttons["Undo"].tap()
          XCTAssertTrue(app.buttons["first-block"].waitForExistence(timeout: 5))
          app.terminate()
        }
      }
    }
  }

  @MainActor
  func testSuggestionRecoveryAndReturn() {
    for gap in [false, true] {
      let app = XCUIApplication()
      app.launchArguments =
        ["--busy", "Day", "standard", "Inspector", "--suggest"] + (gap ? ["--gap"] : [])
      app.launch()
      XCTAssertTrue(app.buttons["Suggest"].waitForExistence(timeout: 10))
      if gap {
        app.buttons["Suggest"].tap()
        XCTAssertTrue(app.buttons["Expand download"].waitForExistence(timeout: 10))
        app.buttons["Edit point 2"].tap()
        XCTAssertTrue(app.buttons["Move point 2"].exists)
      } else {
        app.buttons["Add return"].tap()
        app.buttons["Suggest return"].tap()
        let line = app.staticTexts["compared-line"]
        XCTAssertTrue(line.waitForExistence(timeout: 10))
        XCTAssertEqual(line.label, "Return · Suggestion")
        app.buttons["Use in draft"].tap()
        XCTAssertTrue(app.buttons["Open Outward"].waitForExistence(timeout: 5))
      }
      app.terminate()
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testDepartureHeadland() {
    for mode in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for position in ["Collapsed", "Inspector", "Full list"] {
          for minute in [0, 17, 30] {
            let app = XCUIApplication()
            app.launchArguments = ["--busy", mode, size, position, "--departures", String(minute)]
            app.launch()
            let label = app.staticTexts["departure-time"]
            XCTAssertTrue(label.waitForExistence(timeout: 10))
            let value = String(format: "11:%02d", minute)
            XCTAssertTrue(label.label.contains(value))
            let limit = app.staticTexts["limit-block"]
            XCTAssertTrue(limit.waitForExistence(timeout: 10))
            XCTAssertEqual(app.staticTexts["planned-block"].exists, minute != 0)
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "Headland · \(mode) · \(size) · \(position) · \(value)"
            image.lifetime = .keepAlways
            add(image)
            app.terminate()
          }
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testPairedPasses() {
    for separated in [false, true] {
      let app = XCUIApplication()
      app.launchArguments =
        ["--busy", "Day", "standard", "Collapsed", "--departures", "0"]
        + (separated ? ["--diverging"] : [])
      app.launch()
      let out = app.buttons["crossing-out"]
      let home = app.buttons["crossing-home"]
      XCTAssertTrue(out.waitForExistence(timeout: 15))
      XCTAssertTrue(home.waitForExistence(timeout: 15))
      let loaded = NSPredicate(format: "label CONTAINS %@", "head seas")
      let reading = XCTNSPredicateExpectation(predicate: loaded, object: out)
      XCTAssertEqual(XCTWaiter.wait(for: [reading], timeout: 15), .completed)
      XCTAssertTrue(out.label.contains("1.1 m"))
      let summary = app.staticTexts["return-seas"]
      XCTAssertTrue(summary.waitForExistence(timeout: 10))
      XCTAssertTrue(summary.label.contains("1.1 m"))
      XCTAssertEqual(summary.label.contains("NM along"), separated)
      if !separated {
        XCTAssertTrue(summary.label.contains("17:00"))
        XCTAssertTrue(app.staticTexts["return-margin"].label.contains("+120"))
        XCTAssertTrue(home.label.contains("following seas"))
        XCTAssertTrue(home.label.contains("17:00"))
        app.buttons["Next departure"].tap()
        let changed = XCTNSPredicateExpectation(
          predicate: NSPredicate(format: "label CONTAINS %@", "17:30"), object: home)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 15), .completed)
        XCTAssertTrue(app.staticTexts["planned-block"].exists)
        XCTAssertTrue(summary.label.contains("17:30"))
        XCTAssertTrue(app.staticTexts["return-margin"].label.contains("+90"))
      }
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = separated ? "Independent return" : "Later blocked crossing"
      image.lifetime = .keepAlways
      add(image)
      app.terminate()
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testRefreshCrossing() {
    XCUIDevice.shared.orientation = .portrait
    for mode in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        let app = XCUIApplication()
        app.launchArguments = ["--busy", mode, size, "Full list", "--refresh"]
        app.launch()
        func tap(_ id: String, minimum: CGFloat = 44) {
          let button = app.buttons[id]
          XCTAssertTrue(button.waitForExistence(timeout: 15))
          XCTAssertGreaterThanOrEqual(button.frame.height, minimum, id)
          XCTAssertGreaterThanOrEqual(button.frame.width, minimum, id)
          button.tap()
        }
        tap("planned-changes")
        tap("planned-change-2")
        tap("refresh-comparison")
        let reading = app.buttons["crossing-home"]
        let fresh = XCTNSPredicateExpectation(
          predicate: NSPredicate(format: "label CONTAINS %@", "22"), object: reading)
        XCTAssertEqual(XCTWaiter.wait(for: [fresh], timeout: 15), .completed)
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Return after reconnect · " + mode + " · " + size
        image.lifetime = .keepAlways
        add(image)
        tap("change-back", minimum: 56)
        tap("comparison-version")
        let archived = XCTNSPredicateExpectation(
          predicate: NSPredicate(format: "label CONTAINS %@", "15"), object: reading)
        XCTAssertEqual(XCTWaiter.wait(for: [archived], timeout: 15), .completed)
        app.terminate()
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testBoatPointAndReturnToSearch() {
    for mode in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for height in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", mode, size, height, "--stops"]
          app.launch()
          let confirm = app.buttons["confirm-water"]
          XCTAssertTrue(confirm.waitForExistence(timeout: 15))
          XCTAssertGreaterThanOrEqual(confirm.frame.height, 56)
          let chart = app.descendants(matching: .any)["chart-canvas"]
          XCTAssertTrue(chart.label.contains("Place"))
          XCTAssertTrue(chart.label.contains("Boat point"))
          func capture(_ label: String) {
            let image = XCTAttachment(screenshot: app.screenshot())
            image.name = "\(label) · \(mode) · \(size) · \(height)"
            image.lifetime = .keepAlways
            add(image)
          }
          capture("Place and boat")
          app.buttons["stop-back"].tap()
          let back = app.buttons["stop-back"]
          XCTAssertTrue(back.waitForExistence(timeout: 5))
          XCTAssertGreaterThanOrEqual(back.frame.height, 56)
          back.tap()
          XCTAssertTrue(app.buttons["stop-cafe"].waitForExistence(timeout: 5))
          capture("Search restored")
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testBayPortraitReturn() {
    for mode in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for level in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", mode, size, level, "--bays"]
          app.launch()
          let back = app.buttons["bay-cancel"]
          XCTAssertTrue(back.waitForExistence(timeout: 15))
          XCTAssertGreaterThanOrEqual(back.frame.height, 56)
          let chart = app.descendants(matching: .any)["chart-canvas"]
          let before = chart.label
          let row = app.buttons["bay-row-bay-a"]
          let sheet = app.scrollViews.firstMatch
          let jump = app.buttons["bay-results"]
          XCTAssertTrue(jump.waitForExistence(timeout: 10))
          jump.tap()
          var scrolls = 0
          for _ in 0..<32 where !row.isHittable {
            let start = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.62))
            let end = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.18))
            start.press(
              forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.15)
            scrolls += 1
          }
          print("Interaction count", mode, size, level, "to bay row, one jump, scrolls", scrolls)
          XCTAssertTrue(row.isHittable)
          row.tap()
          XCTAssertTrue(app.buttons["bay-cancel"].waitForExistence(timeout: 5))
          XCTAssertEqual(back.label, "Cancel preview")
          sheet.swipeUp()
          XCTAssertTrue(back.isHittable)
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "Pinned preview · \(mode) · \(size) · \(level)"
          image.lifetime = .keepAlways
          add(image)
          back.tap()
          XCTAssertTrue(row.waitForExistence(timeout: 5))
          XCTAssertEqual(chart.label, before)
          XCTAssertTrue(app.buttons[level].isSelected)
          XCTAssertEqual(back.label, "Close")
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testFreeTripCoast() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for state in ["pending", "live", "frozen", "unsaved", "resume", "history"] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", appearance, size, "Inspector", "--trip", state]
          app.launch()
          XCTAssertTrue(app.otherElements["trip-strip"].waitForExistence(timeout: 10))
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "Free trip · \(appearance) · \(size) · \(state)"
          image.lifetime = .keepAlways
          add(image)
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testMOBPriority() {
    for appearance in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for level in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = [
            "--busy", appearance, size, level, "--mob", "live", "--warning-overlap",
          ]
          app.launch()
          let mark = app.buttons["mob"]
          XCTAssertTrue(mark.waitForExistence(timeout: 10))
          XCTAssertGreaterThanOrEqual(mark.frame.width, 56)
          XCTAssertGreaterThanOrEqual(mark.frame.height, 56)
          XCTAssertGreaterThanOrEqual(app.buttons["status"].frame.minX - mark.frame.maxX, 8)
          mark.tap()
          let strip = app.buttons["mob-reference"]
          XCTAssertTrue(strip.waitForExistence(timeout: 5))
          XCTAssertTrue(strip.label.contains("1 open"))
          mark.tap()
          XCTAssertTrue(
            strip.wait(for: \.label, toEqual: "Collapse MOB 1, Reliable, 2 open", timeout: 5))
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "MOB \(appearance) \(size) \(level)"
          image.lifetime = .keepAlways
          add(image)
          strip.tap()
          XCTAssertTrue(
            strip.wait(for: \.label, toEqual: "Open MOB 1, Reliable, 2 open", timeout: 5))
          app.terminate()
          app.launchArguments = ["--busy", appearance, size, level, "--mob", "cold"]
          app.launch()
          XCTAssertTrue(strip.waitForExistence(timeout: 10))
          XCTAssertEqual(strip.label, "Collapse MOB 1, Reliable, 2 open")
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testMOBOverPresentations() {
    let scenes = [
      ["waiting"], ["finish"], ["live", "--distant"], ["live", "--stops"],
      ["live", "--departures", "0", "--choose-boat"],
      ["live", "--warning-overlap", "--mob-load"],
    ]
    for scene in scenes {
      let app = XCUIApplication()
      app.launchArguments = ["--busy", "Night", "standard", "Full list", "--mob"] + scene
      app.launch()
      let mark = app.buttons["mob"]
      XCTAssertTrue(mark.waitForExistence(timeout: 10))
      if scene.contains("--mob-load") {
        let alarm = app.staticTexts["mob-load"]
        XCTAssertTrue(alarm.waitForExistence(timeout: 10))
        XCTAssertTrue(alarm.label.contains("forecast refresh"))
      }
      if scene.contains("--stops") {
        let field = app.descendants(matching: .any)["boat-coordinate"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 5))
      }
      let chart = app.descendants(matching: .any)["chart-canvas"]
      let before = chart.label
      XCTAssertTrue(mark.isHittable)
      mark.tap()
      let strip = app.buttons["mob-reference"]
      XCTAssertTrue(strip.waitForExistence(timeout: 5))
      XCTAssertTrue(strip.label.contains("1 open"))
      if scene.contains("--mob-load") {
        let feedback = app.staticTexts["frame-metrics"]
        let ready = XCTNSPredicateExpectation(
          predicate: NSPredicate(format: "label MATCHES %@", "[0-9]+ [0-9]+ [0-9]+ [0-9]+"),
          object: feedback)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        let readings = feedback.label.split(separator: " ").compactMap { Int($0) }
        print("Interaction count frame metrics ms MOB fix slowestFrame durable", readings)
        XCTAssertEqual(readings.count, 4)
        if readings.count == 4 {
          XCTAssertLessThanOrEqual(readings[0], 250)
          XCTAssertLessThanOrEqual(readings[1], 1000)
          XCTAssertGreaterThanOrEqual(readings[3], 350)
        }
      }
      if scene.contains("waiting") {
        XCTAssertTrue(strip.label.contains("Position unavailable"))
        XCTAssertEqual(chart.label, before)
      }
      if scene.contains("--distant") { XCTAssertNotEqual(chart.label, before) }
      let capture = XCTAttachment(screenshot: app.screenshot())
      capture.name = "MOB " + scene.joined(separator: " ")
      capture.lifetime = .keepAlways
      add(capture)
      strip.tap()
      XCTAssertTrue(
        strip.wait(
          for: \.label, toEqual: strip.label.replacingOccurrences(of: "Collapse", with: "Open"),
          timeout: 5))
      XCTAssertEqual(before, chart.label)
      if scene.contains("finish") { XCTAssertFalse(app.buttons["Finish and save"].exists) }
      app.terminate()
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testGuidedCoast() {
    for mode in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for (level, state) in [
          ("Collapsed", "held"), ("Inspector", "panned"), ("Full list", "paused"),
        ] {
          let app = XCUIApplication()
          app.launchArguments = ["--busy", mode, size, level, "--guided", state]
          app.launch()
          let helm = app.buttons["live-instruments"]
          XCTAssertTrue(helm.waitForExistence(timeout: 10))
          XCTAssertTrue(helm.label.contains("Turn 1"))
          if size == "largest" {
            XCTAssertTrue(app.descendants(matching: .any)["next-turn"].isHittable)
          }
          XCTAssertTrue(app.otherElements["chart-canvas"].label.contains("Turn 1"))
          XCTAssertTrue(app.buttons["mob"].isHittable)
          let image = XCTAttachment(screenshot: app.screenshot())
          image.name = "Guidance · \(mode) · \(size) · \(level) · \(state)"
          image.lifetime = .keepAlways
          add(image)
          if state == "panned" {
            let center = app.buttons["helm-recenter"]
            XCTAssertTrue(center.isHittable)
            center.tap()
            XCTAssertFalse(center.exists)
          } else if state == "paused" {
            XCTAssertTrue(helm.label.contains("Reference only"))
            app.buttons["mob"].tap()
            XCTAssertTrue(app.buttons["mob-reference"].waitForExistence(timeout: 5))
            let paused = XCTAttachment(screenshot: app.screenshot())
            paused.name = "Reference only and MOB · \(mode) · \(size)"
            paused.lifetime = .keepAlways
            add(paused)
          } else {
            XCTAssertTrue(
              (app.buttons["helm-orientation"].value as? String)?.contains("held") == true)
            helm.tap()
            XCTAssertTrue(app.buttons["Full list"].isSelected)
          }
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testDetourScenes() {
    for mode in ["Day", "Night"] {
      for size in ["standard", "largest"] {
        for level in ["Collapsed", "Inspector", "Full list"] {
          let app = XCUIApplication()
          app.launchArguments = [
            "--busy", mode, size, level, "--guided", mode == "Day" ? "detour" : "divert-home",
          ]
          app.launch()
          let helm = app.buttons["live-instruments"]
          XCTAssertTrue(helm.waitForExistence(timeout: 10))
          XCTAssertTrue(helm.label.contains("Turn 1"))
          if size == "largest" {
            XCTAssertTrue(app.descendants(matching: .any)["next-turn"].isHittable)
          }
          XCTAssertTrue(app.otherElements["chart-canvas"].label.contains("Turn 1"))
          let mob = app.buttons["mob"]
          XCTAssertTrue(mob.isHittable)
          func capture(_ detail: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = "Detour · \(mode) · \(size) · \(level) · \(detail)"
            shot.lifetime = .keepAlways
            add(shot)
          }
          capture("Deviation")
          if level == "Full list" {
            func reach(_ button: XCUIElement) {
              // XCTest scrolls to an existing control before tapping. Repeated
              // full swipes can skip it completely, especially at large type.
              XCTAssertTrue(button.waitForExistence(timeout: 10))
              XCTAssertTrue(button.isEnabled)
              button.tap()
            }
            reach(app.buttons["rejoin"])
            reach(app.buttons["Check rejoin"])
            XCTAssertTrue(app.buttons["Edit rejoin"].waitForExistence(timeout: 10))
            capture("Review")
            mob.tap()
            XCTAssertTrue(app.buttons["mob-reference"].waitForExistence(timeout: 5))
            capture("MOB")
          }
          app.terminate()
        }
      }
    }
  }
}

extension AndiamoUITests {
  // XCTest can sample the chart behind a clipped row. Measure the actual
  // visible fragment in sRGB, requiring a flat background and repeated ink
  // pixels from the app palette. Never use isolated outlier pixels.
  private static func edgeContrast(_ image: CGImage, frame: CGRect, screen: CGRect) -> Double? {
    guard !screen.isEmpty, !frame.isEmpty else { return nil }
    let sx = CGFloat(image.width) / screen.width
    let sy = CGFloat(image.height) / screen.height
    let rect = frame.offsetBy(dx: -screen.minX, dy: -screen.minY)
      .applying(CGAffineTransform(scaleX: sx, y: sy)).integral.insetBy(dx: 1, dy: 1)
    guard rect.width > 2, rect.height > 2, let crop = image.cropping(to: rect),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: crop.width, height: crop.height,
        bitsPerComponent: 8, bytesPerRow: crop.width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
      let data = context.data
    else { return nil }
    context.draw(crop, in: CGRect(x: 0, y: 0, width: crop.width, height: crop.height))
    let pixels = data.assumingMemoryBound(to: UInt8.self)
    let count = crop.width * crop.height
    var histogram: [Int: Int] = [:]
    for offset in stride(from: 0, to: count * 4, by: 4) {
      let rgb = Int(pixels[offset]) << 16 | Int(pixels[offset + 1]) << 8 | Int(pixels[offset + 2])
      histogram[rgb, default: 0] += 1
    }
    func luminance(_ rgb: Int) -> Double {
      func channel(_ shift: Int) -> Double {
        let s = Double((rgb >> shift) & 255) / 255
        return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }
    guard let paper = histogram.max(by: { $0.value < $1.value }),
      paper.value > count / 2, [0xF3F1D9, 0x304645, 0x004DB8, 0x84C9FF].contains(paper.key)
    else { return nil }
    let palette = [
      0x092940, 0xD3F0F6, 0x904800, 0xFFBD74, 0xAE2030, 0xFF9AA5,
      0x004DB8, 0x84C9FF, 0xF3F1D9, 0x304645,
    ]
    let visible = palette.filter { $0 != paper.key && histogram[$0, default: 0] >= 12 }
    let base = luminance(paper.key)
    return visible.map { ink in
      let value = luminance(ink)
      return (max(base, value) + 0.05) / (min(base, value) + 0.05)
    }.min()
  }

  @MainActor
  private func auditWithTimeoutRecovery(
    _ app: XCUIApplication, _ name: String, _ type: XCUIAccessibilityAuditType,
    inspect: @escaping (XCUIAccessibilityAuditIssue) throws -> Bool
  ) throws {
    for attempt in 1...3 {
      do {
        try app.performAccessibilityAudit(for: type) { try inspect($0) }
        return
      } catch let error as NSError {
        guard error.domain == "com.apple.xcode.xctest.accessibilityAudit", error.code == -56,
          attempt < 3
        else { throw error }
        // The hosted simulator may still be processing the last audit.
        // Preserve any reported issue and repeat only the interrupted scan.
        print("Audit finding timeout", name, type.rawValue, attempt)
        Thread.sleep(forTimeInterval: Double(attempt * 3))
      }
    }
  }

  @MainActor
  private func auditDecision(_ app: XCUIApplication, _ name: String) throws {
    let image = XCTAttachment(screenshot: app.screenshot())
    image.name = name
    image.lifetime = .keepAlways
    add(image)
    // Keep the type sweep independent of the pixel and geometry passes.
    // XCTest needs the system type environment when changing categories.
    let types: [XCUIAccessibilityAuditType] = [
      .dynamicType, .contrast, .all.subtracting([.dynamicType, .contrast]),
    ]
    for type in types {
      let strip = app.scrollViews.firstMatch
      let screen = app.frame
      let pixels = type == .contrast ? app.screenshot().image.cgImage : nil
      let viewport = type == .contrast && strip.exists ? strip.frame : CGRect.zero
      try auditWithTimeoutRecovery(app, name, type) { issue in
        guard let element = issue.element else { return false }
        let label = element.label
        let rect = element.frame
        guard rect.minY.isFinite, rect.maxY.isFinite else { return false }
        if type == .contrast, !viewport.isEmpty, !rect.isEmpty, !viewport.contains(rect),
          !label.isEmpty,
          strip.descendants(matching: element.elementType)
            .matching(NSPredicate(format: "label == %@", label)).count == 1
        {
          let fragment = viewport.intersection(rect)
          if fragment.isEmpty && !element.isHittable {
            print(
              "Audit finding offscreen contrast", name, label.prefix(48), Int(rect.minY),
              Int(rect.maxY), Int(viewport.minY), Int(viewport.maxY))
            return true
          }
          if let pixels, let ratio = Self.edgeContrast(pixels, frame: fragment, screen: screen) {
            print("Audit finding edge contrast ×100", name, label.prefix(48), Int(ratio * 100))
            return ratio >= 4.5
          }
        }
        print(
          "Audit finding", name, issue.compactDescription, label.prefix(48), Int(rect.minY),
          Int(rect.maxY))
        return false
      }
    }
  }

  @MainActor
  func testOpeningPlanningAudit() throws {
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.resetAuthorizationStatus(for: .location)
    app.launch()
    defer { app.terminate() }
    let start = app.buttons["start-free-trip"]
    XCTAssertTrue(start.waitForExistence(timeout: 15))
    XCTAssertTrue(start.isHittable)
    XCTAssertFalse(
      XCUIApplication(bundleIdentifier: "com.apple.springboard").alerts.firstMatch.exists)
    try auditDecision(app, "Opening chart")
    let search = app.buttons["search-stops"]
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    XCTAssertTrue(app.textFields["stop-search"].waitForExistence(timeout: 5))
    try auditDecision(app, "Local search")
    app.buttons["stop-back"].tap()
    let plan = app.buttons["Plan"]
    XCTAssertTrue(plan.waitForExistence(timeout: 5))
    plan.tap()
    XCTAssertTrue(app.buttons["Create passage"].waitForExistence(timeout: 5))
    try auditDecision(app, "New passage without a boat")
  }

  @MainActor
  func testFuelAudit() throws {
    XCUIDevice.shared.orientation = .portrait
    for (mode, size, minute) in [("Day", "standard", "0"), ("Night", "largest", "30")] {
      let app = XCUIApplication()
      app.launchArguments = ["--busy", mode, size, "Inspector", "--departures", minute, "--fuel"]
      if app.launchArguments.contains("largest") {
        app.launchArguments += [
          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
      }
      app.launch()
      defer { app.terminate() }
      let fuel = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Fuel estimate."))
        .firstMatch
      XCTAssertTrue(fuel.waitForExistence(timeout: 15))
      let blocked = minute == "30"
      XCTAssertEqual(app.staticTexts["planned-block"].exists, blocked)
      XCTAssertEqual(fuel.label.contains("Fuel to bring"), !blocked)
      XCTAssertEqual(fuel.label.contains("Hypothetical"), blocked)
      XCTAssertTrue(fuel.label.contains("136 litres"))
      fuel.tap()
      let close = app.buttons["Back to departures"]
      XCTAssertTrue(close.waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["Next departure"].exists)
      let total = app.descendants(matching: .any).matching(
        NSPredicate(
          format: "label BEGINSWITH %@ AND label CONTAINS %@ AND label CONTAINS %@",
          "Round trip", "96 litres", "€192")
      ).firstMatch
      XCTAssertTrue(total.waitForExistence(timeout: 5))
      XCTAssertEqual(total.label.contains("Hypothetical"), blocked)
      XCTAssertTrue(app.textFields["Personal reserve in litres"].exists)
      try auditDecision(app, "Fuel · \(mode) · \(size) · 11:\(minute)")
      close.tap()
      XCTAssertTrue(app.buttons["Next departure"].waitForExistence(timeout: 5))
    }
  }

  @MainActor
  func testSeparateClearanceAudit() throws {
    XCUIDevice.shared.orientation = .portrait
    for inbound in [false, true] {
      let app = XCUIApplication()
      let direction = inbound ? "Return" : "Outward"
      app.launchArguments =
        [
          "--busy", inbound ? "Night" : "Day", inbound ? "largest" : "standard", "Inspector",
          "--clearance",
        ] + (inbound ? ["--return"] : [])
      if app.launchArguments.contains("largest") {
        app.launchArguments += [
          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
      }
      app.launch()
      defer { app.terminate() }
      let pending = app.buttons.matching(
        NSPredicate(format: "label BEGINSWITH %@", "Review estimate"))
      XCTAssertTrue(pending.firstMatch.waitForExistence(timeout: 15))
      XCTAssertEqual(pending.count, 2)
      pending.firstMatch.tap()
      let decision = app.buttons["Acknowledge this estimate"]
      XCTAssertTrue(decision.waitForExistence(timeout: 5))
      XCTAssertGreaterThanOrEqual(decision.frame.height, 56)
      let first = app.staticTexts["issue-focus"].label
      try auditDecision(app, direction + " · First estimate")
      decision.tap()
      XCTAssertTrue(
        app.staticTexts["Acknowledged · Shortfall remains"].waitForExistence(timeout: 5))
      app.buttons["Next pending estimate"].tap()
      XCTAssertTrue(decision.waitForExistence(timeout: 5))
      XCTAssertNotEqual(app.staticTexts["issue-focus"].label, first)
      try auditDecision(app, direction + " · Separate decision")
      decision.tap()
      XCTAssertTrue(
        app.staticTexts["Acknowledged · Shortfall remains"].waitForExistence(timeout: 5))
      XCTAssertFalse(app.buttons["Next pending estimate"].exists)
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testDeniedColdChart() {
    let app = XCUIApplication()
    app.launchEnvironment["ANDIAMO_DENY_NETWORK"] = "1"
    for _ in 0..<2 {
      app.launch()
      XCTAssertTrue(app.staticTexts["transport-audit"].waitForExistence(timeout: 15))
      XCTAssertTrue(app.buttons["start-free-trip"].exists)
      XCTAssertTrue(app.staticTexts["transport-audit"].label.contains("Denied both · 0 responses"))
      app.terminate()
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testStayAndAlarmDecisions() throws {
    for (scene, mode, size, level) in [
      ("stay", "Day", "standard", "Inspector"),
      ("stay-block", "Day", "largest", "Collapsed"),
      ("stay-review", "Night", "largest", "Full list"),
      ("stay-final", "Night", "standard", "Inspector"),
      ("alarm-return", "Night", "largest", "Full list"),
      ("alarms", "Day", "standard", "Collapsed"),
    ] {
      let app = XCUIApplication()
      app.launchArguments = ["--busy", mode, size, level, "--guided", scene]
      if app.launchArguments.contains("largest") {
        app.launchArguments += [
          "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL",
        ]
      }
      app.launch()
      defer { app.terminate() }
      let mob = app.buttons["mob"]
      XCTAssertTrue(mob.waitForExistence(timeout: 15))
      XCTAssertTrue(mob.isHittable)
      XCTAssertGreaterThanOrEqual(mob.frame.width, 56)
      XCTAssertGreaterThanOrEqual(mob.frame.height, 56)
      if scene.hasPrefix("alarm") {
        XCTAssertTrue(app.buttons["status"].isHittable)
        app.buttons["status"].tap()
        XCTAssertTrue(app.scrollViews["trip-alerts"].waitForExistence(timeout: 5))
      } else if scene == "stay-review" {
        let review = app.staticTexts.matching(
          NSPredicate(format: "label BEGINSWITH %@", "Review · Home"))
        XCTAssertTrue(review.firstMatch.waitForExistence(timeout: 5))
      } else if scene == "stay-final" {
        XCTAssertTrue(app.buttons["live-instruments"].exists)
      }
      try auditDecision(app, "\(scene) · \(mode) · \(size) · \(level)")
      mob.tap()
      XCTAssertTrue(app.buttons["mob-reference"].waitForExistence(timeout: 5))
    }
  }
}

extension AndiamoUITests {
  @MainActor
  func testAppearanceKeepsOpeningChart() {
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launch()
    defer { app.terminate() }
    XCTAssertTrue(app.buttons["start-free-trip"].waitForExistence(timeout: 15))
    for key in ["search-stops", "Plan", "start-free-trip"] {
      let button = app.buttons[key]
      XCTAssertTrue(button.isHittable, key)
      XCTAssertGreaterThanOrEqual(button.frame.height, 56, key)
      XCTAssertGreaterThanOrEqual(button.frame.width, 56, key)
    }
    let canvas = app.descendants(matching: .any)["chart-canvas"]
    let initial = canvas.label
    let frame = canvas.frame
    let control = app.buttons["appearance"]
    for choice in ["Day", "Night", "System"] {
      XCTAssertTrue(control.isHittable)
      control.tap()
      let option = app.buttons[choice]
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      option.tap()
      XCTAssertEqual(control.value as? String, choice)
      XCTAssertTrue(app.buttons["Collapsed"].isSelected)
      XCTAssertEqual(canvas.label, initial)
      XCTAssertEqual(canvas.frame, frame)
      let image = XCTAttachment(screenshot: app.screenshot())
      image.name = "Opening chart · " + choice
      image.lifetime = .keepAlways
      add(image)
    }
  }
}
