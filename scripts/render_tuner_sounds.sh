#!/bin/sh
# Renders takes of the Vision Pro app's sounds to WAV files, to listen to. Needs a Mac with Xcode.
#
#     scripts/render_tuner_sounds.sh [output-directory] [takes-per-sound]
#
# The sounds are synthesized by the app's own engine, compiled here from its sources, so what is
# written is what the app plays: each sound as its patch is written, and a number of takes with
# the variation a play has, all at the volume the app plays the sound at by default.
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
build=$(mktemp -d)
trap 'rm -rf "$build"' EXIT
swiftc -O -parse-as-library \
    "$root/ios/TightbeamTunerVision/Sound/SoundSynth.swift" \
    "$root/ios/TightbeamTunerVision/Sound/TunerSounds.swift" \
    "$root/scripts/render_tuner_sounds.swift" \
    -o "$build/render-tuner-sounds"
"$build/render-tuner-sounds" "${1:-tuner-sounds}" "${2:-4}"
