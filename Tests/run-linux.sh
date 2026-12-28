#!/bin/bash
# Runs all tests that work without a Mac. Needs the Swift compiler.
cd "$(dirname "$0")/.."
core=$(echo App/{PictureGeometry,FlatMap,CameraView,Page,EdgeFinder,PageSolver,Steadier,PageSearch,PageFitter,PageScan,PageTracker,WallTracker,HandMask,PictureLayout,TestReport,TestClip,Coach}.swift)
folder=$(mktemp -d)
swiftc -O -swift-version 5 $core Tests/Logic/main.swift -o "$folder/logic" && "$folder/logic" &
swiftc -O -swift-version 5 $core Tests/MakeBelieveRoom.swift Tests/Page/main.swift -o "$folder/page" && "$folder/page" &
swiftc -O -swift-version 5 $core Tests/MakeBelieveRoom.swift Tests/WhiteDesk/main.swift -o "$folder/white" && "$folder/white" &
swiftc -O -swift-version 5 $core Tests/MakeBelieveRoom.swift Tests/Wall/main.swift -o "$folder/wall" && "$folder/wall" &

# Fail if any of them failed.
result=0
for test in $(jobs -p); do
  wait "$test" || result=1
done
# This one measures how fast the styles are, so nothing else may run beside it.
swiftc -O -swift-version 5 App/PictureFilter.swift Tests/Filters/main.swift -o "$folder/filters" && "$folder/filters" || result=1
exit $result
