export PATH := $(CURDIR)/.tools/usr/bin:$(PATH)
export LD_LIBRARY_PATH := $(CURDIR)/.tools/usr/lib/x86_64-linux-gnu:$(LD_LIBRARY_PATH)
export CPATH := $(CURDIR)/.tools/usr/include
export LIBRARY_PATH := $(CURDIR)/.tools/usr/lib/x86_64-linux-gnu
export SWIFTPM_MODULECACHE_OVERRIDE := $(CURDIR)/.build/module-cache
export XDG_CACHE_HOME := $(CURDIR)/.tools/cache
files = Package.swift Sources Tests App UITests
.PHONY: bootstrap check test format lint build integration unit ui benchmark-coasts replay-offline
bootstrap:
	bash Scripts/bootstrap.sh
format:
	swift-format format -irp $(files)
lint:
	swift-format lint -rsp $(files)
build:
	swift build -j 4 -Xswiftc -warnings-as-errors
test:
	swift test -j 4 $(if $(FILTER),--filter '$(FILTER)')
unit:
	$(MAKE) test FILTER=CoastTests
integration:
	$(MAKE) test FILTER=IntegrationTests
check: lint build test
ui:
	xcodebuild test -project Andiamo.xcodeproj -scheme Andiamo -destination 'platform=iOS Simulator,name=iPhone 17'

benchmark-coasts:
	swift build -c release -j 4 --product Bench
	python3 Scripts/benchmark.py

replay-offline: build
	$(MAKE) test FILTER=passageWriteFailure
	python3 Scripts/replay.py
	python3 Scripts/replayStops.py
	python3 Scripts/replayTrips.py
	$(MAKE) test FILTER='[Ss]tay|[Pp]lanHome|[Aa]rrival|[Dd]etour|[Rr]ejoin|[Dd]eviation|guidance|[Ff]ollowCheck|Helm|Orientation|[Bb]ayRoute|[Vv]isitShelter|[Ss]top|Meteo|ForecastDownload|SeaPassage|departure|PortZone|[Ss]uggestion|WaterRouter|Corridor|PlotTests|[Pp]assage|[Gg]eodesic|LegCheck|[Ee]vidence|[Ss]eabed|SceneTests|TideStore|tideVisit|Ticon|[Hh]armonics|WarningFocusTests|warning|WeatherFeed|NavigationFeed|directoryToGeometry|headersBeforeBody|verifiedNeighbors|reopenCold|rejectMalformed'

.PHONY: live-warnings
live-warnings:
	LIVE_WARNINGS=1 $(MAKE) test FILTER=liveWarningFeeds

.PHONY: live-tides
live-tides:
	LIVE_TIDES=1 $(MAKE) test FILTER=liveTides

.PHONY: live-leg
live-leg:
	python3 Scripts/surveys.py --verify
	LIVE_LEG=1 $(MAKE) test FILTER='liveLegEvidence|liveLegSeabed'
