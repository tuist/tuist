package main

const stateDir = "Library/Application Support/TuistSandbox"

// The guest can read, but not execute, the share after a resume, so the CLI
// runs from a copy in the place Amp's installer uses.
var sharedAmp = "/Volumes/My Shared Files/sandbox-tools/amp"
