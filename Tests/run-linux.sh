#!/bin/bash
# Runs all tests that work without a Mac. Needs the Swift compiler.
cd "$(dirname "$0")/.."
core=$(echo App/{PictureGeometry,FlatMap,CameraView,Page,EdgeFinder,PageSolver,PageOutlineShape,PageBend,PrintMemory,Glide,Steadier,PageSearch,PageFitter,PageScan,PageTracker,WallTracker,HandMask,PenFinder,ReportKeeper,ViewZoom,PictureLayout,TestReport,TestClip,Coach,LostRoom,TableGuess}.swift)
folder=$(mktemp -d)
swiftc -O -swift-version 5 $core Tests/Logic/main.swift -o "$folder/logic" && "$folder/logic" &
swiftc -O -swift-version 5 $core Tests/MakeBelieveRoom.swift Tests/Page/main.swift -o "$folder/page" && "$folder/page" &
swiftc -O -swift-version 5 $core Tests/MakeBelieveRoom.swift Tests/WhiteDesk/main.swift -o "$folder/white" && "$folder/white" &
swiftc -O -swift-version 5 $core Tests/MakeBelieveRoom.swift Tests/Wall/main.swift -o "$folder/wall" && "$folder/wall" &
# Drawing sessions that went wrong once, see Tests/Simulator.
swiftc -O -swift-version 5 $core Tests/Simulator/{Session,Film,main}.swift -o "$folder/simulator" &&
  printf '%s\n' 5 102 111 126 143 235 246 247 317 320 529 717 923 1058 | xargs -P4 -I{} "$folder/simulator" {} 1 &&
  printf '%s\n' 2011 2012 2030 2176 2204 | xargs -P4 -I{} "$folder/simulator" {} 1 --hard &

# Fail if any of them failed.
result=0
for test in $(jobs -p); do
  wait "$test" || result=1
done
# This one measures how fast the styles are, so nothing else may run beside it.
swiftc -O -swift-version 5 App/PictureFilter.swift Tests/Filters/main.swift -o "$folder/filters" && "$folder/filters" || result=1
exit $result
