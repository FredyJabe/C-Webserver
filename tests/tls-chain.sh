#!/usr/bin/env bash
set -euo pipefail

# Run against a built .NET assembly; the generated root is trusted only by curl.
server_dll="$(realpath "${1:-bin/Release/net10.0/CWebserver.dll}")"
workdir="$(mktemp -d)"
pid=""
stop_server() {
    if [[ -n "$pid" ]]; then
        kill "$pid" 2>/dev/null || true
        wait "$pid" 2>/dev/null || true
        pid=""
    fi
}
cleanup() {
    stop_server
    rm -rf "$workdir"
}
trap cleanup EXIT

cd "$workdir"
openssl req -x509 -newkey rsa:2048 -nodes -keyout root.key -out root.pem \
    -days 2 -subj '/CN=CS-Webserver Test Root' \
    -addext 'basicConstraints=critical,CA:TRUE' \
    -addext 'keyUsage=critical,keyCertSign,cRLSign'
openssl req -new -newkey rsa:2048 -nodes -keyout intermediate.key \
    -out intermediate.csr -subj '/CN=CS-Webserver Test Intermediate'
cat > intermediate.ext <<'EOF'
basicConstraints=critical,CA:TRUE,pathlen:0
keyUsage=critical,keyCertSign,cRLSign
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
EOF
openssl x509 -req -in intermediate.csr -CA root.pem -CAkey root.key \
    -CAcreateserial -out intermediate.pem -days 2 -extfile intermediate.ext
openssl req -new -newkey rsa:2048 -nodes -keyout leaf.key \
    -out leaf.csr -subj '/CN=localhost'
cat > leaf.ext <<'EOF'
basicConstraints=critical,CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost
subjectKeyIdentifier=hash
authorityKeyIdentifier=keyid,issuer
EOF
openssl x509 -req -in leaf.csr -CA intermediate.pem -CAkey intermediate.key \
    -CAcreateserial -out leaf.pem -days 2 -extfile leaf.ext
cat leaf.pem intermediate.pem > fullchain.pem
openssl pkcs8 -topk8 -in leaf.key -out encrypted.key -passout pass:test-password
openssl pkcs12 -export -in leaf.pem -inkey leaf.key -certfile intermediate.pem \
    -out server.pfx -passout pass:test-password

write_config() {
    cat > config.yaml <<'EOF'
port: 18080
contentPath: ./content
https:
  enabled: true
  port: 18443
  certificate:
EOF
}

check_tls() {
    local label="$1"
    dotnet "$server_dll" > server.log 2>&1 &
    pid=$!
    # No -k or intermediate in the client trust bundle: success requires the
    # server to send the intermediate and the leaf to match localhost.
    for attempt in {1..20}; do
        if [[ "$(curl --silent --show-error --fail --noproxy '*' \
            --cacert root.pem --connect-timeout 1 --max-time 2 \
            https://localhost:18443/health 2>/dev/null || true)" == healthy ]]; then
            echo "PASS: $label"
            stop_server
            return 0
        fi
        if ! kill -0 "$pid" 2>/dev/null; then
            break
        fi
        sleep 0.5
    done
    echo "FAIL: $label" >&2
    cat server.log >&2
    return 1
}

write_config
cat >> config.yaml <<'EOF'
    pem:
      usePem: true
      certPath: ./fullchain.pem
      keyPath: ./leaf.key
EOF
check_tls 'full-chain PEM'

write_config
cat >> config.yaml <<'EOF'
    pem:
      usePem: true
      certPath: ./leaf.pem
      keyPath: ./encrypted.key
      keyPass: test-password
      chainPath: ./intermediate.pem
EOF
check_tls 'separate intermediate PEM with encrypted key'

write_config
cat >> config.yaml <<'EOF'
    path: ./server.pfx
    pass: test-password
EOF
check_tls 'PFX with embedded intermediate'
