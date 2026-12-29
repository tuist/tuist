#!/usr/bin/env bash
# Decides whether a push to main skips canary: only when the first line of its
# head commit's message contains "(hotfix)". A body may mention the marker, for
# example to describe this rule, so it never counts.
#
# HEAD_MESSAGE holds the message, empty on a dispatch. Writes
# `is-hotfix=true|false` to GITHUB_OUTPUT.
set -euo pipefail

subject="${HEAD_MESSAGE%%$'\n'*}"
hotfix=false
# The marker counts in any case.
shopt -s nocasematch
if [[ "$subject" == *"(hotfix)"* ]]; then hotfix=true; fi
echo "is-hotfix=$hotfix" >> "$GITHUB_OUTPUT"
