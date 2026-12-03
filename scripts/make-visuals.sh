#!/bin/zsh
# Rebuilds the README/portfolio visuals from the latest demo recording (run scripts/record-demo.sh first).
# Only real recorded frames, cropped and scaled; headings, labels and the arrow are added.
# Needs the portfolio's fonts: FONTS=<folder with newsreader.ttf, sans.ttf, sans-regular.ttf> (default: ~/Projects/kevincoj.github.io/outputs/portfolio-preview/assets).
# Writes evidence/visuals/: social-1280x640.png and card-1280x800.png (syllabus → checklist → Google Calendar), steps-syllabus.png, steps-quickadd.png (+ untitled -plain and one-column -phone versions for the portfolio).
set -e
cd "$(dirname "$0")/.."
FONTS=${FONTS:-$HOME/Projects/kevincoj.github.io/outputs/portfolio-preview/assets}
work=$(mktemp -d)
swiftc -O -o "$work/grab" scripts/visuals/grab-frame.swift
swiftc -O -o "$work/compose" scripts/visuals/compose.swift
mkdir -p "$work/frames" evidence/visuals
cp demo/frames/scene*.png demo/frames/schedule.png "$work/frames/"
# Scene 1 moments not saved as stills: the clean syllabus (before the drag) and the full drag selection.
"$work/grab" demo/speedate-scene1-syllabus.mp4 ${SYLLABUS_AT:-2.4} "$work/frames/syllabus.png"
"$work/grab" demo/speedate-scene1-syllabus.mp4 ${DRAG_AT:-3.6} "$work/frames/drag.png"
"$work/compose" "$work/frames" "$FONTS" evidence/visuals
rm -rf "$work"
echo "Look at evidence/visuals/ before copying: the drag and syllabus moments are fixed times (DRAG_AT, SYLLABUS_AT)."
