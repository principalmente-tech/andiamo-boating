# Apple verification

Use the [standard macOS 26 image](https://github.com/actions/runner-images/blob/main/images/macos/macos-26-Readme.md) with [Xcode 26.6 and the iOS 26.5 SDK](https://developer.apple.com/xcode/system-requirements/). Keep the deployment target at 26.0 in both targets and the package. Install the 26.5 simulator runtime with iPhone 17e, iPhone 17 and iPhone 17 Pro Max. From a clean checkout on macOS, use a fresh temporary directory and the shared scheme.

```sh
set -eu
export DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer
results=$(mktemp -d)
xcodebuild -version
xcodebuild -showsdks
xcrun simctl list devices available
swift test --force-resolved-versions --no-parallel -Xswiftc -Osize
locks=Andiamo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$locks"
cp Package.resolved "$locks/"
for device in 'iPhone 17' 'iPhone 17e' 'iPhone 17 Pro Max'
do
  xcodebuild clean build test -project Andiamo.xcodeproj -scheme Andiamo \
    -onlyUsePackageVersionsFromResolvedFile ONLY_ACTIVE_ARCH=YES SWIFT_ENABLE_EXPLICIT_MODULES=NO SWIFT_OPTIMIZATION_LEVEL=-Osize -parallel-testing-enabled NO \
    -destination "platform=iOS Simulator,name=$device,OS=26.5" \
    -resultBundlePath "$results/$device.xcresult" CODE_SIGNING_ALLOWED=NO
done
```

## Public verification procedure

The owner superseded the private billing preflight for Phase 20, including fixes and independent QA. Recheck PUBLIC visibility on principalmente-tech/andiamo-boating immediately before each request. Stop if private or unknown. Standard hosted runners only, zero spend, one workflow with three parallel macos-26-intel jobs within GitHub’s hosted job limits, at most 96 MiB of sanitized evidence retained one day (32 MiB per device). Each simulator first runs the four decision audits during its clean build. On success it restarts the simulator to clear the audit host and runs all remaining UI methods against that build with test-without-building. The runner checks the count and success of each disjoint group and retains both sets of results. The workflow retains an interrupted audit log and allows one full fresh audit group after a simulator restart only for accessibility transport timeouts with no assertions or findings. A failed or incomplete group cannot satisfy the gate. The current phone job also runs both package suites and both real profiles. Never send local commit history. Inspect the full diff, tracked and new files for personal data, secrets, signing material, logs, downloads and generated products. Keep attribution. Use only the authorized Agentico isolated generic-author snapshot. Publication remains separate and manual.

```sh
git diff HEAD
git ls-files --others --exclude-standard
test "$(gh repo view principalmente-tech/andiamo-boating --json visibility --jq .visibility)" = PUBLIC &&
  "$AGENTICO_BIN" verify-remote andiamo-boating
```

Record the returned repository, verification/51344253db0a9e02 branch, full SHA and tree. Set repository, branch and sha from the receipt. Within 370 minutes of submission, look up exactly one matching push, inspect its run_id and save the diagnostics to a fresh evidence_dir outside the checkout even on failure.

```sh
gh run list -R "$repository" --branch "$branch" --commit "$sha" --event push
gh api "repos/$repository/actions/runs/$run_id" --jq '[.path,.event,.head_branch,.head_sha,.head_commit.tree_id,.html_url,.status,.conclusion]'
gh run view "$run_id" -R "$repository" --exit-status
gh run download "$run_id" -R "$repository" --dir "$evidence_dir"
```

Match .github/workflows/ios-verification.yml, push identity, tree, attempt and report.json to the receipt. Require complete success, both package suites and three native destinations. Inspect individual omissions, audits, scenes, cold journeys, performance and real download profiles separately. A green test job alone cannot establish these. Reject missing, ambiguous, stale or partial evidence. Repeat after any change and independently for QA.

## Personal device

Open the project locally in Xcode, select the Andiamo app target, sign in to your Apple Account under Settings → Accounts, and select your Personal Team under Signing & Capabilities with automatic signing. Choose a unique bundle ID you can keep. Connect and trust your iPhone, enable Developer Mode, choose that phone and Run. Keep team settings, device details, certificates and provisioning profiles local.

[Personal Team profiles expire seven days after issuance](https://developer.apple.com/help/account/basics/about-your-developer-account/). Before travel, rebuild and reinstall in place with the same team and bundle ID. Never delete the app to renew it. Reopen your saved trips, waypoints and areas, then quit and relaunch offline to check detail and records. Plan for another renewal if the trip outlasts the profile.

Set tree and attempt from the matching receipt and run metadata. Validate the extracted directory before human review.

```sh
python3 -B Scripts/verification.py "$evidence_dir" "$sha" "$tree" "$run_id" "$attempt"
```

The debug-only profile launch uses public rectangles and an isolated folder per coast. The cold process receives ANDIAMO_DENY_NETWORK before startup. Counts include failed controls. Disk usage samples logical file sizes every 100 ms, which can miss transients. The elapsed interval covers opening, queuing and extraction. Inspect holes, missing fields, overruns and failed transfers before drawing conclusions. The simulated fixes and stay clock do not establish GPS accuracy.


The public exercise routes bend offshore around the Portofino and Cyrenaica headlands. An injected floating debris report and simulated loss of fixes and detail exercise the foreground coordinator. The training clock advances 1,000 seconds before the approach fix. The real download and denied reopen must agree on feature count, holes and forecast series. Require a selected feature, an alarm record, a gap, a stop and independent return. Liguria repeats the outing with a free start and diversion. The Cyrenaica routing measurement uses a separate straight 20 NM open-water segment. Allow up to 600 seconds for each installation and 240 seconds for its cold replay within the overall job limit.
