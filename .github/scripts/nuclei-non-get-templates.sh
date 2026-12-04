#!/usr/bin/env bash
#
# Lists, one path per line, every template under the given nuclei-templates
# directories that can send a request other than GET or HEAD: a `method:`
# other than GET/HEAD, or a raw request whose request line uses another verb.
# external-vulnerability-scan.yml excludes them so the scan of production
# only reads. Over-matching is harmless (the template is skipped); the
# workflow's dry run checks nothing else gets through.
#
# Usage: nuclei-non-get-templates.sh <dir>...
set -euo pipefail

# GNU grep -P: any upper-case verb except GET and HEAD.
grep -rlP --include='*.yaml' \
  '^[\s-]*method:\s*["\x27]?(?!GET\b|HEAD\b)[A-Z]|^[\s|-]*(?!GET |HEAD )[A-Z]+ +\S.* +HTTP/' \
  "$@" | sort || true
