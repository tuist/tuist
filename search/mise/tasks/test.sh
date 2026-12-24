#!/usr/bin/env bash
#MISE description "Build Docker image and verify TypeSense starts healthy"
#MISE raw=true
set -euo pipefail

IMAGE_NAME="tuist/search:test"
CONTAINER_NAME="search-test-$$"

echo "Verifying release indexing skips without a GitHub token..."
skip_output=$(env -u GITHUB_TOKEN -u TYPESENSE_API_KEY -u TYPESENSE_HOST ./bin/index-github-releases)
grep -Fq "Skipping GitHub release indexing: GITHUB_TOKEN is not configured" <<< "$skip_output"

echo "Verifying the GitHub App key is exchanged for a correctly signed token request..."
app_dir=$(mktemp -d)
openssl genrsa -out "$app_dir/key.pem" 2048 2>/dev/null
openssl rsa -in "$app_dir/key.pem" -pubout -out "$app_dir/public.pem" 2>/dev/null
cat > "$app_dir/curl" <<'CURL'
#!/usr/bin/env bash
set -euo pipefail
[ -z "${STUB_CURL_FAILS:-}" ] || exit 22
url="${!#}"
[ "$url" = "https://api.github.com/app/installations/456/access_tokens" ]
for arg in "$@"; do case "$arg" in "Authorization: Bearer "*) jwt="${arg#Authorization: Bearer }" ;; esac; done
IFS=. read -r header payload signature <<< "$jwt"
decode() { local s; s=$(tr '_-' '/+' <<< "$1"); while [ $((${#s} % 4)) -ne 0 ]; do s="$s="; done; printf '%s' "$s" | openssl base64 -d -A; }
decode "$signature" > "$STUB_DIR/signature"
printf '%s.%s' "$header" "$payload" | openssl dgst -sha256 -verify "$STUB_DIR/public.pem" -signature "$STUB_DIR/signature" >&2
decode "$payload" | jq -e --argjson now "$(date +%s)" '.iss == "123" and .iat <= $now and .exp > $now and .exp - .iat <= 600' >&2
echo '{"token":"minted"}'
CURL
chmod +x "$app_dir/curl"
app_env=(env PATH="$app_dir:$PATH" STUB_DIR="$app_dir" GITHUB_TOKEN=static GITHUB_APP_ID=123 GITHUB_APP_INSTALLATION_ID=456 GITHUB_APP_PRIVATE_KEY="$(cat "$app_dir/key.pem")")
[ "$("${app_env[@]}" ./bin/github-token)" = "minted" ]
for broken in STUB_CURL_FAILS=1 GITHUB_APP_ID=; do
  if "${app_env[@]}" "$broken" ./bin/github-token > /dev/null 2>&1; then
    echo "A broken GitHub App configuration ($broken) did not fail"
    exit 1
  fi
done
rm -rf "$app_dir"

cleanup() { docker rm -f "$CONTAINER_NAME" 2>/dev/null || true; }
trap cleanup EXIT

echo "Building Docker image..."
docker build --build-context certificate-trust=../infra/certificate-trust -t "$IMAGE_NAME" .

echo "Starting container..."
docker run -d --name "$CONTAINER_NAME" \
  -e TYPESENSE_API_KEY=test \
  -e TYPESENSE_DATA_DIR=/tmp/typesense-data \
  -e TYPESENSE_ENABLE_CORS=true \
  -p 18108:8108 \
  "$IMAGE_NAME"

for i in $(seq 1 30); do
  if curl -sf http://localhost:18108/health > /dev/null 2>&1; then
    echo "Health check passed"
    exit 0
  fi
  sleep 1
done

echo "Health check failed"
docker logs "$CONTAINER_NAME"
exit 1
