#!/bin/sh
# Runs the program, then draws the video from what it printed. Needs Blood and Xcode on a Mac.
# video/voice has the narration, one clip for each line in story.swift, recorded with ElevenLabs.
set -e
cd "$(dirname "$0")/.."
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
blood run -- timeline > "$build/timeline.txt"
blood run -- pieces > "$build/pieces.txt"
swiftc -O -suppress-warnings -o "$build/story" video/story.swift
"$build/story" "$build/timeline.txt" "$build/pieces.txt" "$build/story.mp4" --voice video/voice
mv "$build/story.mp4" video/
