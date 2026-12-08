#!/bin/bash
# Verify the image the way Galaxy's Docker runner uses it, in both modes.
#
#   test_image.sh [IMAGE]      default: @CONTAINER@ from tool/macros.xml
#
# Exits non-zero if any check fails.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMG=${1:-$(sed -n 's|.*@CONTAINER@">\([^<]*\)<.*|\1|p' "$HERE/../../tool/macros.xml")}
S=$(mktemp -d)
P="--platform linux/amd64"
PORT=${PORT:-3300}
# The restrictions config/job_conf.yml recommends for a multi-user server. The
# sessions below run under them, so a change that needs a capability or a
# setuid helper fails here first.
HARDEN="--cap-drop=ALL --security-opt=no-new-privileges"
FAILED=0
check() { if [ "$2" = "$3" ]; then echo "ok   $1 ($2)"; else echo "FAIL $1: got '$2', wanted '$3'"; FAILED=1; fi; }
wait_for() { # url -> last http code, after up to 60s
    local code=000 i
    for i in $(seq 1 30); do
        code=$(curl -s -o /dev/null -w '%{http_code}' "$1")
        [ "$code" = 200 ] && break
        sleep 2
    done
    echo "$code"
}
# Simulate Galaxy's docker run: tool_script.sh as the command, uid 10001, the job
# directory mounted and used as the working directory. $1 is the EP_PATH line.
launch() {
    JOB=$(mktemp -d "$S/jobdir.XXXX"); chmod 777 "$JOB"
    mkdir -p "$JOB/inputs"; printf 'chr1\t1\t2\n' > "$JOB/inputs/dataset_1.dat"
    cat > "$JOB/tool_script.sh" << TS
$1
export GALAXY_URL=http://example.invalid/galaxy API_KEY=fake HISTORY_ID=abc
mkdir -p workspace/inputs && ln -sf /jobdir/inputs/dataset_1.dat 'workspace/inputs/regions.bed' && exec /opt/galaxy-vscode/start.sh
TS
    CID=$(docker run -d $P $HARDEN --user 10001:10001 -w /jobdir -v "$JOB:/jobdir" -p "$PORT:3000" "$IMG" /bin/sh /jobdir/tool_script.sh)
}
finish() {
    docker logs "$CID" 2>&1 | grep -i "error\|denied" | head -3
    docker rm -f "$CID" > /dev/null
    chmod -R u+w "$JOB" 2>/dev/null; rm -rf "$JOB"
}

echo "== image: $IMG"
docker inspect "$IMG" --format 'Entrypoint={{json .Config.Entrypoint}} Cmd={{json .Config.Cmd}} User={{.Config.User}}' || exit 1

echo "== 1. a command passed to docker run must execute (not be swallowed)"
out=$(docker run --rm $P "$IMG" /bin/sh -c 'echo COMMAND-RAN; for c in python3 R gcloud micromamba conda-pack batch galaxy-run bucket; do command -v $c; done | wc -l')
check "command ran" "$(echo "$out" | head -1)" COMMAND-RAN
check "python3, R, gcloud, micromamba, conda-pack, batch, galaxy-run, bucket on PATH" "$(echo "$out" | tail -1 | tr -d ' ')" 8
out=$(docker run --rm $P -e GALAXY_BATCH_BUCKET=gs://b -e GALAXY_BATCH_PROJECT=p -e GALAXY_BATCH_REGION=r "$IMG" \
    /bin/sh -c 'batch run --dry-run --cpus 2 Rscript x.R | grep -c -e "\"imageUri\": \"$GALAXY_VSCODE_IMAGE\"" -e "\"cpuMilli\": 2000"')
check "batch run --dry-run uses this image and the requested CPUs" "$out" 2
out=$(docker run --rm $P -e GALAXY_BATCH_BUCKET=gs://b -e GALAXY_BATCH_NETWORK=n -e PROJECT=p2 -e REGION=r2 "$IMG" \
    /bin/sh -c 'batch run --dry-run Rscript x.R | grep -c -e "regions/r2\"" -e "projects/p2/global/networks/n\""')
check "batch takes the project and region from PROJECT and REGION" "$out" 2
out=$(docker run --rm $P "$IMG" /bin/sh -c 'galaxy-get --help | grep -c -e --history; galaxy-put --help | grep -c -e --history' | tr "\n" " ")
check "galaxy-get and galaxy-put offer --history" "$out" "2 2 "
# A stand-in Galaxy on plain http that, like Galaxy behind Terra, redirects a
# download to an https address on its own host and port.
out=$(docker run --rm $P "$IMG" python3 -c '
import sys, threading
from http.server import BaseHTTPRequestHandler, HTTPServer
sys.path.insert(0, "/opt/galaxy-vscode/bin")
import requests
from _galaxy_http import pin
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/download":
            self.send_response(302); self.send_header("Location", "https://127.0.0.1:%d/display" % port); self.end_headers()
        else:
            self.send_response(200); self.end_headers(); self.wfile.write(b"DATA")
srv = HTTPServer(("127.0.0.1", 0), H); port = srv.server_address[1]
threading.Thread(target=srv.serve_forever, daemon=True).start()
url = "http://127.0.0.1:%d" % port
try:
    requests.get(url + "/download", timeout=5); print("unpinned-ok")
except requests.exceptions.SSLError:
    print("unpinned-fails")
pin(url)
print(requests.get(url + "/download", timeout=5).text)
' 2>&1 | tr "\n" " ")
check "an https redirect to GALAXY_URL's own http port is followed over http" "$out" "unpinned-fails DATA "
out=$(docker run --rm $P "$IMG" python3 -c 'import bioblend, ipykernel, numpy, pandas, scipy, sklearn, matplotlib, seaborn; print("IMPORTS-OK")' 2>&1 | tail -1)
check "python data stack imports" "$out" IMPORTS-OK
out=$(docker run --rm $P "$IMG" /bin/sh -c 'python3 -c "import sys; print(\"%d.%d\" % sys.version_info[:2])"; jupyter kernelspec list | grep -c -E "^ *(python3|ir) "; gcloud --version > /dev/null 2>&1 && echo gcloud-ok' 2>/dev/null | tr '\n' ' ')
check "Python 3.13, python3 and ir kernels registered, gcloud still runs" "$out" "3.13 2 gcloud-ok "
out=$(docker run --rm $P --user 10001:10001 -e HOME=/tmp/h "$IMG" /bin/sh -c 'mkdir -p /tmp/h && pip install --quiet --no-warn-script-location cowsay > /dev/null 2>&1; python3 -c "import cowsay; print(cowsay.__file__.split(\"/lib/\")[0])"' 2>&1 | tail -1)
check "pip install as the session user lands in the user's home" "$out" /tmp/h/.local

echo "== 1b. no route to root, including for uid 1000 (the base image's sudo user)"
out=$(docker run --rm $P --user 1000:1000 "$IMG" /bin/sh -c 'command -v sudo; find / -xdev -type f -perm /6000 2>/dev/null; echo END' | tr '\n' ' ')
check "no sudo, no setuid or setgid files" "$out" "END "

echo "== 2. path mode: EP_PATH as Galaxy injects it (no trailing slash)"
launch 'export EP_PATH=/galaxy/its/ep/1/tok'
check "GET /galaxy/its/ep/1/tok/" "$(wait_for "http://localhost:$PORT/galaxy/its/ep/1/tok/")" 200
# The server also answers the workbench page at "/" itself, so probe another path.
check "GET /other (outside the base path)" "$(curl -s -o /dev/null -w '%{http_code}' "http://localhost:$PORT/other")" 404
check "input link" "$(readlink "$JOB/workspace/inputs/regions.bed")" /jobdir/inputs/dataset_1.dat
check "workspace README written" "$(ls "$JOB/workspace/README.md" > /dev/null 2>&1 && echo yes)" yes
check "README leaves out Batch off Google Cloud" "$(grep -c -e 'send it to Batch' -e 'gcloud auth revoke' "$JOB/workspace/README.md" | tr -d ' ')" 1
check "Machine settings.json written" "$(ls "$JOB/home/data/Machine/settings.json" > /dev/null 2>&1 && echo yes)" yes
# The terminal's shell: /bin/sh would leave it without arrow keys and history.
check "the server runs with SHELL=/bin/bash" "$(docker exec "$CID" sh -c 'for e in /proc/[0-9]*/environ; do tr "\\0" "\\n" < $e 2>/dev/null | grep "^SHELL="; done | sort -u' | tr '\n' ' ')" "SHELL=/bin/bash "
check "the terminal prompt is the directory name, a space and \$>" "$(docker exec -e HOME=/jobdir/home "$CID" bash -ic 'cd /tmp && echo "${PS1@P}"' 2>/dev/null)" 'tmp $> '
# Settings the browser would otherwise take from its own storage: sent in the page.
page=$(curl -s "http://localhost:$PORT/galaxy/its/ep/1/tok/")
check "workspace trust is off in the page configuration" "$(echo "$page" | grep -c 'enableWorkspaceTrust&quot;:false')" 1
check "extension auto-update is off in the page configuration" "$(echo "$page" | grep -c 'extensions.autoUpdate&quot;:false')" 1
check "chat features are off in the page configuration" "$(echo "$page" | grep -c 'chat.disableAIFeatures&quot;:true')" 1
check "the README is the startup editor in the page configuration" "$(echo "$page" | grep -c 'workbench.startupEditor&quot;:&quot;readme')" 1
# A proxy's default port must not end up in the address the browser is given
# (notebook output breaks when it does); any other port must.
fwd() { curl -s -H 'X-Forwarded-Host: galaxy.example.org' -H "X-Forwarded-Port: $1" "http://localhost:$PORT/galaxy/its/ep/1/tok/" | grep -o 'remoteAuthority&quot;:&quot;[^&]*' | cut -d';' -f3; }
check "forwarded port 443 is left out of the server address" "$(fwd 443)" galaxy.example.org
check "forwarded port 8443 is kept in the server address" "$(fwd 8443)" galaxy.example.org:8443
finish

echo "== 3. domain mode: Galaxy injects an EMPTY EP_PATH; start.sh must serve from /"
launch 'export EP_PATH='
check "GET /" "$(wait_for "http://localhost:$PORT/")" 200
finish

echo "== 4. EP_PATH unset altogether"
launch 'unset EP_PATH'
check "GET /" "$(wait_for "http://localhost:$PORT/")" 200
finish

rmdir "$S" 2>/dev/null
[ "$FAILED" = 0 ] && echo "== all checks passed" || echo "== FAILURES above"
exit "$FAILED"
