#!/usr/bin/env bash
set -euo pipefail

server_dll="$(realpath "${1:-bin/Release/net10.0/CWebserver.dll}")"
workdir="$(mktemp -d)"
pid=""
cleanup() {
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
    fi
    rm -rf "$workdir"
}
trap cleanup EXIT

cd "$workdir"
mkdir content
cat > config.yaml <<'EOF'
port: 18081
contentPath: ./content
https:
  enabled: false
EOF

dotnet "$server_dll" > server.log 2>&1 &
pid=$!
url='http://127.0.0.1:18081'
ready=false
for attempt in {1..20}; do
    if [[ "$(curl --silent --fail --noproxy '*' --max-time 2 "$url/health" || true)" == healthy ]]; then
        ready=true
        break
    fi
    if ! kill -0 "$pid" 2>/dev/null; then
        break
    fi
    sleep 0.5
done
if [[ "$ready" != true ]]; then
    cat server.log >&2
    exit 1
fi

check_type() {
    local file="$1" expected="$2" actual
    # Headers are extension-based; non-SVG fixtures need not be real media.
    if [[ ! -f "content/$file" ]]; then
        printf 'fixture' > "content/$file"
    fi
    actual="$(curl --silent --show-error --fail --noproxy '*' --max-time 5 \
        --output response.bin --write-out '%{content_type}' "$url/$file")"
    if [[ "${actual%%;*}" != "$expected" ]]; then
        echo "FAIL: $file expected $expected, got $actual" >&2
        exit 1
    fi
    cmp "content/$file" response.bin
    echo "PASS: $file ($actual)"
}

printf '%s' '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><rect width="16" height="16"/></svg>' > content/icon.svg
check_type icon.svg image/svg+xml
check_type icon.SVG image/svg+xml
check_type test.webp image/webp
check_type test.avif image/avif
check_type test.ico image/x-icon
check_type test.bmp image/bmp
check_type test.woff font/woff
check_type test.woff2 font/woff2
check_type test.ttf font/ttf
check_type test.otf font/otf
check_type test.htm text/html
check_type test.wasm application/wasm
check_type test.pdf application/pdf
check_type test.png image/png
check_type test.unknown application/octet-stream
