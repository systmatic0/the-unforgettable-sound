#!/bin/zsh
# Copies what the iPhone app shares with the Mac app into iPhone/App/Shared (run by
# install.sh before each build): the visualizer (web/visualizer.js, its icons) and the
# Swift that feeds it (Visualizer.swift: the spectrum; Beats.swift: the beat).
# Edit the originals, not the copies.
set -e
cd "${0:A:h}"
S=App/Shared
mkdir -p $S
cp ../web/visualizer.js ../web/alien.svg ../web/icons/wizard.svg ../web/icons/hero.svg $S/
cp ../Sources/UnforgettableSound/Visualizer.swift ../Sources/UnforgettableSound/Beats.swift $S/
