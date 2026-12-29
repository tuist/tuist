package main

// Linux guests run on Apple Silicon hosts as nested-virtualization sandboxes.
const stateDir = ".local/state/tuist-sandbox"

// The host shares a macOS build of the Amp CLI, so Linux guests always use
// Amp's installer.
var sharedAmp = ""
