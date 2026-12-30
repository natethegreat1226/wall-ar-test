#!/bin/bash
# Builds and runs Tests/Mac. Needs a Mac with Xcode.
#   run.sh pages      finding a page with Vision
#   run.sh drawing    the picture and the hand mask, needs a real graphics chip
set -e
cd "$(dirname "$0")/../.."
xcrun swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos15.0" \
  App/{PictureGeometry,CameraView,Page,EdgeFinder,PageSolver,PageOutlineShape,PageBend,PrintMemory,Steadier,PageSearch,PageFitter,PageScan,PageTracker,WallTracker,HandMask,PenFinder,PenWorker,PictureLayout,TableGuess,PageDetector,PageWorker,PictureEntity,VideoRecorder}.swift \
  Tests/MakeBelieveRoom.swift Tests/Mac/main.swift -o /tmp/mac-tests
/tmp/mac-tests "$@"
