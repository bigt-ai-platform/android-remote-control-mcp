#!/usr/bin/env bash
# Local end-to-end pairing test against the connected phone.
#
# Steps:
#   1. clean the app from the device (uninstall release + debug GMS/FOSS packages)
#   2. install a fresh APK, grant accessibility/notification access, start the
#      app UI and the on-phone MCP server, and forward the server to the host
#   3. read the phone's single-use pairing code from its UI
#   4. start ../dai/scripts/dev.sh web (local auth/gateway/indexer/feed/dai/web)
#   5. run the local bigt.ai Mobile auto-pair link in Playwright and verify the
#      local dai backend stored the phone, reaches it, and can call mobile_status
#
# Defaults to a connected Android device over adb. HarmonyOS devices use hdc
# (accepted as "hdb" too); the app must be a built HAP and the device online.
#
# Usage:
#   scripts/e2e-local-pairing.sh             # clean + install + start + pair + verify
#   scripts/e2e-local-pairing.sh --build     # rebuild gms debug APK first
#   scripts/e2e-local-pairing.sh --apk PATH  # install a specific APK/HAP
#   scripts/e2e-local-pairing.sh --no-clean  # keep existing app data
#
# Environment:
#   TRANSPORT=auto|adb|hdc   device transport (hdb is an alias for hdc)
#   SERIAL=<id>              adb serial / hdc target (default first online device)
#   APK=<path>               package to install (default gms debug APK, else out/)
#   PKG=<application id>     override package/bundle id
#   HOST_PORT=18080          host side of the adb forward to the phone's :8080
#   PHONE_NAME=<label>       name given to the paired phone
#   START_DAI_WEB=1          run ../dai/scripts/dev.sh web (0 reuses a running stack)
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DAI_DIR="${DAI_DIR:-$ROOT/../dai}"
TRANSPORT="${TRANSPORT:-auto}"
SERIAL="${SERIAL:-${DEVICE:-}}"
HOST_PORT="${HOST_PORT:-18080}"
DEVICE_PORT="${PORT:-8080}"
WEB_PORT="${WEB_PORT:-3000}"
WEB_URL="${WEB_URL:-http://localhost:${WEB_PORT}}"
DAI_URL="${DAI_URL:-http://localhost:8106}"
START_DAI_WEB="${START_DAI_WEB:-1}"
BUILD=0
CLEANUP=1
APK="${APK:-}"
PKG="${PKG:-}"
PHONE_NAME="${PHONE_NAME:-}"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --build) BUILD=1 ;;
    --apk) APK="${2:?missing path after --apk}"; shift ;;
    --serial|--device) SERIAL="${2:?missing id after $1}"; shift ;;
    --transport) TRANSPORT="${2:?missing transport after --transport}"; shift ;;
    --phone-name) PHONE_NAME="${2:?missing name after --phone-name}"; shift ;;
    --no-clean) CLEANUP=0 ;;
    --help|-h) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1 (see --help)" >&2; exit 2 ;;
  esac
  shift
done

info() { printf '\n== %s ==\n' "$*"; }
pass() { printf '  \033[32mPASS\033[0m %s\n' "$*"; }
warn() { printf '  \033[33mWARN\033[0m %s\n' "$*"; }
fail() { printf '  \033[31mFAIL\033[0m %s\n' "$*" >&2; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || fail "missing required tool: $1"; }
need curl
need python3

TMP="$(mktemp -d "${TMPDIR:-/tmp}/dai-local-pair-XXXXXX")"
ADB=""
HDC=""
FORWARD_SET=0
SERVER_STARTED=0

cleanup() {
  if [ "$FORWARD_SET" = 1 ]; then
    d_forward_remove >/dev/null 2>&1 || true
  fi
  if [ "$SERVER_STARTED" = 1 ]; then
    d_stop_server >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

find_adb() {
  if [ -n "$ADB" ]; then return; fi
  local c
  for c in "${ANDROID_HOME:-}/platform-tools/adb" "${ANDROID_SDK_ROOT:-}/platform-tools/adb" \
    "$(command -v adb 2>/dev/null || true)" "$HOME/android-sdk/platform-tools/adb" \
    "$HOME/develop/android-sdk/platform-tools/adb"; do
    if [ -n "$c" ] && [ -x "$c" ]; then ADB="$c"; return; fi
  done
}

find_hdc() {
  if [ -n "$HDC" ]; then return; fi
  local c
  for c in "$(command -v hdc 2>/dev/null || true)" "$HOME/ohos-sdk/sdk7/toolchains/hdc" \
    "$HOME/ohos-sdk/sdk/toolchains/hdc" \
    "$HOME/ohos-sdk/hmos26/command-line-tools/sdk/default/openharmony/toolchains/hdc"; do
    if [ -n "$c" ] && [ -x "$c" ]; then HDC="$c"; return; fi
  done
}

adb_has_device() {
  [ -n "$ADB" ] || return 1
  if [ -n "$SERIAL" ]; then
    "$ADB" devices | awk -v s="$SERIAL" '$1 == s && $2 == "device" { found=1 } END { exit found ? 0 : 1 }'
  else
    "$ADB" devices | awk 'NR > 1 && $2 == "device" { found=1 } END { exit found ? 0 : 1 }'
  fi
}

hdc_has_target() {
  [ -n "$HDC" ] || return 1
  local out
  out="$("$HDC" list targets -v 2>/dev/null || true)"
  if [ -n "$SERIAL" ]; then
    printf '%s\n' "$out" | awk -v s="$SERIAL" '$1 == s && tolower($0) !~ /offline|empty/ { found=1 } END { exit found ? 0 : 1 }'
  else
    printf '%s\n' "$out" | awk 'NF && tolower($0) !~ /offline|empty/ { found=1 } END { exit found ? 0 : 1 }'
  fi
}

case "$TRANSPORT" in
  auto)
    find_adb
    if adb_has_device; then
      TRANSPORT=adb
    else
      find_hdc
      if hdc_has_target; then TRANSPORT=hdc; else
        fail "no online adb device or hdc target (adb: $ADB, hdc: $HDC)"
      fi
    fi
    ;;
  adb)
    find_adb
    adb_has_device || fail "no online adb device (adb: ${ADB:-not found}; serial: ${SERIAL:-first})"
    ;;
  hdc|hdb)
    TRANSPORT=hdc
    find_hdc
    hdc_has_target || fail "no online hdc target (hdc: ${HDC:-not found}; target: ${SERIAL:-first})"
    ;;
  *) fail "unknown transport '$TRANSPORT' (use auto, adb or hdc)" ;;
esac

if [ "$TRANSPORT" = adb ] && [ -z "$SERIAL" ]; then
  SERIAL="$("$ADB" devices | awk 'NR > 1 && $2 == "device" { print $1; exit }')"
fi
if [ "$TRANSPORT" = hdc ] && [ -z "$SERIAL" ]; then
  SERIAL="$("$HDC" list targets -v 2>/dev/null | awk 'NF && tolower($0) !~ /offline|empty/ { print $1; exit }')"
fi

run_dev() {
  if [ "$TRANSPORT" = adb ]; then
    "$ADB" ${SERIAL:+-s "$SERIAL"} "$@"
  else
    "$HDC" ${SERIAL:+-t "$SERIAL"} "$@"
  fi
}
d_shell() { run_dev shell "$@"; }
d_install() {
  if [ "$TRANSPORT" = adb ]; then run_dev install "$APK"; else run_dev install -r "$APK"; fi
}
d_uninstall() { run_dev uninstall "$1"; }
d_forward() {
  if [ "$TRANSPORT" = adb ]; then run_dev forward "tcp:${HOST_PORT}" "tcp:${DEVICE_PORT}"; else run_dev fport "tcp:${HOST_PORT}" "tcp:${DEVICE_PORT}"; fi
}
d_forward_remove() {
  if [ "$TRANSPORT" = adb ]; then run_dev forward --remove "tcp:${HOST_PORT}"; else run_dev fport rm "tcp:${HOST_PORT}"; fi
}
d_start_main() {
  if [ "$TRANSPORT" = adb ]; then
    d_shell am start -W -n "$PKG/com.danielealbano.androidremotecontrolmcp.ui.MainActivity"
  else
    d_shell aa start -a "${OHOS_ABILITY:-EntryAbility}" -b "$PKG"
  fi
}
d_force_stop() {
  if [ "$TRANSPORT" = adb ]; then d_shell am force-stop "$PKG"; else d_shell aa force-stop "$PKG"; fi
}
d_start_server() {
  if [ "$TRANSPORT" = adb ]; then
    d_shell am start -n "$PKG/com.danielealbano.androidremotecontrolmcp.services.mcp.AdbServiceTrampolineActivity" --es action start
  fi
}
d_stop_server() {
  if [ "$TRANSPORT" = adb ]; then
    d_shell am start -n "$PKG/com.danielealbano.androidremotecontrolmcp.services.mcp.AdbServiceTrampolineActivity" --es action stop
  else
    d_force_stop
  fi
}

# ── Resolve package + APK ───────────────────────────────────────────────────
if [ "$TRANSPORT" = hdc ]; then
  if [ -z "$APK" ]; then
    APK="$(ls -t "$ROOT"/out/MobileAgent-release-*.hap "$ROOT"/out/MobileAgent-debug-*.hap 2>/dev/null | head -n 1 || true)"
  fi
  [ -n "$APK" ] && [ -f "$APK" ] || fail "no HAP found — pass --apk PATH or build one (got: ${APK:-none})"
  PKG="${PKG:-com.danielealbano.androidremotecontrolmcp}"
else
  if [ "$BUILD" = 1 ]; then
    info "build gms debug APK"
    ( cd "$ROOT" && ./gradlew :app:assembleGmsDebug ) || fail "gradle build failed"
  fi
  if [ -z "$APK" ]; then
    if [ -f "$ROOT/app/build/outputs/apk/gms/debug/app-gms-debug.apk" ]; then
      APK="$ROOT/app/build/outputs/apk/gms/debug/app-gms-debug.apk"
    else
      APK="$(ls -t "$ROOT"/out/MobileAgent-gms-release-*.apk 2>/dev/null | head -n 1 || true)"
      [ -n "$APK" ] || APK="$(ls -t "$ROOT"/out/MobileAgent-*.apk 2>/dev/null | head -n 1 || true)"
    fi
  fi
  [ -n "$APK" ] && [ -f "$APK" ] || fail "no APK found — pass --apk PATH or run with --build"
  if [ -z "$PKG" ]; then
    case "$APK" in
      *foss.debug*|*/foss/debug/*) PKG="com.danielealbano.androidremotecontrolmcp.foss.debug" ;;
      *gms.debug*|*/gms/debug/*|*debug*.apk) PKG="com.danielealbano.androidremotecontrolmcp.gms.debug" ;;
      *) PKG="com.danielealbano.androidremotecontrolmcp" ;;
    esac
  fi
fi
echo "  device: $TRANSPORT ${SERIAL}  package: $PKG"
echo "  apk:    $APK"

# ── 1. Clean up every installed variant ─────────────────────────────────────
if [ "$CLEANUP" = 1 ]; then
  info "cleanup app from device"
  for p in com.danielealbano.androidremotecontrolmcp \
           com.danielealbano.androidremotecontrolmcp.gms.debug \
           com.danielealbano.androidremotecontrolmcp.foss.debug; do
    if [ "$TRANSPORT" = adb ]; then
      if d_shell pm path "$p" 2>/dev/null | grep -q '^package:'; then
        d_shell am force-stop "$p" >/dev/null 2>&1 || true
        out="$(d_uninstall "$p" 2>&1 || true)"
        if printf '%s' "$out" | grep -q 'Success'; then pass "removed $p"; else warn "could not remove $p: $out"; fi
      else
        echo "  not installed: $p"
      fi
    else
      out="$(d_uninstall "$p" 2>&1 || true)"
      if printf '%s' "$out" | grep -qiE 'success|finish|uninstall'; then pass "removed $p"; fi
    fi
  done
  d_forward_remove >/dev/null 2>&1 || true
fi

# ── 2. Fresh install + start UI + server ────────────────────────────────────
info "install app"
out="$(d_install 2>&1 || true)"
printf '%s\n' "$out" | tail -5 | sed 's/^/  /'
if [ "$TRANSPORT" = adb ]; then
  printf '%s' "$out" | grep -q 'Success' || fail "adb install failed"
  d_shell pm path "$PKG" 2>/dev/null | grep -q '^package:' || fail "package $PKG not installed after install"
else
  printf '%s' "$out" | grep -qiE 'success|finish' || fail "hdc install failed"
fi
pass "installed $PKG"

info "grant access + configure for local adb forward"
if [ "$TRANSPORT" = adb ]; then
  SERVICE="$PKG/com.danielealbano.androidremotecontrolmcp.services.accessibility.McpAccessibilityService"
  LISTENER="$PKG/com.danielealbano.androidremotecontrolmcp.services.notifications.McpNotificationListenerService"
  d_shell settings put secure enabled_accessibility_services "$SERVICE" >/dev/null 2>&1 || true
  d_shell settings put secure accessibility_enabled 1 >/dev/null 2>&1 || true
  d_shell cmd notification allow_listener "$LISTENER" >/dev/null 2>&1 || \
    d_shell settings put secure enabled_notification_listeners "$LISTENER" >/dev/null 2>&1 || true
  for perm in android.permission.POST_NOTIFICATIONS android.permission.CAMERA \
              android.permission.RECORD_AUDIO android.permission.ACCESS_FINE_LOCATION \
              android.permission.ACCESS_COARSE_LOCATION; do
    d_shell pm grant "$PKG" "$perm" >/dev/null 2>&1 || true
  done
  # local pairing uses the adb forward, so keep the tunnel out of the way
  d_shell am broadcast -a com.danielealbano.androidremotecontrolmcp.ADB_CONFIGURE \
    -n "$PKG/com.danielealbano.androidremotecontrolmcp.services.mcp.AdbConfigReceiver" \
    --ez tunnel_enabled false --ez bearer_token_enabled true --ez oauth_enabled true \
    --ez tool_call_indicator_enabled false --ei port "$DEVICE_PORT" \
    --es binding_address 127.0.0.1 >/dev/null 2>&1 || true
  enabled_setting="$(d_shell settings get secure enabled_accessibility_services 2>/dev/null | tr -d '\r' || true)"
  if printf '%s' "$enabled_setting" | grep -q "$PKG/"; then
    pass "accessibility service enabled"
  else
    warn "could not enable accessibility via adb (device may require manual Settings grants)"
  fi
fi

info "start app"
if [ "$TRANSPORT" = adb ]; then
  d_shell input keyevent KEYCODE_WAKEUP >/dev/null 2>&1 || true
  d_shell wm dismiss-keyguard >/dev/null 2>&1 || true
fi
out="$(d_start_main 2>&1 || true)"
printf '%s\n' "$out" | tail -3 | sed 's/^/  /'
sleep 2
if [ "$TRANSPORT" = adb ]; then
  pid="$(d_shell pidof "$PKG" 2>/dev/null | tr -d '\r' || true)"
  [ -n "$pid" ] || fail "app process did not start for $PKG"
  pass "app started (pid $pid)"
fi

info "start on-phone MCP server + forward :$HOST_PORT -> device :$DEVICE_PORT"
d_forward >/dev/null 2>&1 || true
FORWARD_SET=1
if [ "$TRANSPORT" = adb ]; then
  d_start_server >/dev/null 2>&1 || true
  SERVER_STARTED=1
fi
BASE="http://127.0.0.1:${HOST_PORT}"
healthy=0
for _ in $(seq 1 30); do
  if curl -fsS --max-time 2 "$BASE/health" >/dev/null 2>&1; then healthy=1; break; fi
  sleep 1
done
if [ "$healthy" != 1 ] && [ "$TRANSPORT" = hdc ]; then
  # HarmonyOS shows Start Server in the app UI instead of an adb trampoline.
  python3 - "$HDC" "$SERIAL" "$TMP" <<'PY' || true
import json, re, subprocess, sys
hdc, serial, tmp = sys.argv[1:4]
def run(*args):
    cmd = [hdc] + (["-t", serial] if serial else []) + list(args)
    return subprocess.run(cmd, text=True, capture_output=True).stdout
run("shell", "uitest dumpLayout -p /data/local/tmp/e2e_ui.json")
run("file", "recv", "/data/local/tmp/e2e_ui.json", f"{tmp}/ui.json")
try:
    data = json.load(open(f"{tmp}/ui.json"))
except Exception:
    sys.exit(0)
def nodes(obj):
    if isinstance(obj, dict):
        attrs = obj.get("attributes") if isinstance(obj.get("attributes"), dict) else obj
        yield attrs
        for value in obj.values():
            yield from nodes(value)
    elif isinstance(obj, list):
        for item in obj:
            yield from nodes(item)
for attrs in nodes(data):
    text = str(attrs.get("text") or attrs.get("content") or "")
    if "Start Server" not in text:
        continue
    nums = [int(n) for n in re.findall(r"-?\d+", str(attrs.get("bounds") or attrs.get("rect") or ""))]
    if len(nums) >= 4:
        x = (nums[0] + nums[2]) // 2
        y = (nums[1] + nums[3]) // 2
        run("shell", f"uitest uiInput click {x} {y}")
        break
PY
  for _ in $(seq 1 30); do
    if curl -fsS --max-time 2 "$BASE/health" >/dev/null 2>&1; then healthy=1; break; fi
    sleep 1
  done
fi
if [ "$healthy" = 1 ]; then
  health_json="$(curl -fsS --max-time 3 "$BASE/health")"
  pass "on-phone server healthy at $BASE: $health_json"
else
  warn "server did not answer /health at $BASE"
  if [ "$TRANSPORT" = adb ]; then
    out="$(d_shell logcat -d -t 200 -s MCP:McpServer MCP:McpServiceTrampoline 2>/dev/null | tail -40 || true)"
    printf '%s\n' "$out" | sed 's/^/  /'
  fi
  fail "on-phone server did not become healthy within 30s"
fi

# ── 3. Read the pairing code from the app UI ────────────────────────────────
info "read pairing code from app UI"
CODE=""
if [ "$TRANSPORT" = adb ]; then
  d_shell am start -n "$PKG/com.danielealbano.androidremotecontrolmcp.ui.MainActivity" >/dev/null 2>&1 || true
  # The pairing code lives on the Settings tab, not the Server tab: tap the middle bottom-nav item.
  screen_size="$(d_shell wm size 2>/dev/null | tr -d '\r' | awk '/Override size:/{split($3,a,"x")} /Physical size:/{split($3,b,"x")} END{if (a[1]) print a[1], a[2]; else print b[1], b[2]}')"
  set -- $screen_size
  W="${1:-1080}"
  H="${2:-2412}"
  d_shell input tap $((W / 2)) $((H - H / 20)) >/dev/null 2>&1 || true
  sleep 1
  d_shell input swipe 540 800 540 2000 200 >/dev/null 2>&1 || true
  d_shell input swipe 540 800 540 2000 200 >/dev/null 2>&1 || true
  for _ in $(seq 1 12); do
    focus="$(d_shell dumpsys window 2>/dev/null | grep -m1 -E 'mCurrentFocus|mFocusedApp' || true)"
    if ! printf '%s' "$focus" | grep -q "$PKG"; then
      d_shell input keyevent KEYCODE_BACK >/dev/null 2>&1 || true
      d_shell am start -n "$PKG/com.danielealbano.androidremotecontrolmcp.ui.MainActivity" >/dev/null 2>&1 || true
      sleep 2
    fi
    d_shell uiautomator dump /sdcard/e2e_pairing_ui.xml >/dev/null 2>&1 || true
    d_shell cat /sdcard/e2e_pairing_ui.xml 2>/dev/null | tr -d '\r' >"$TMP/ui.xml" || true
    CODE="$(python3 - "$TMP/ui.xml" <<'PY'
import re, sys, xml.etree.ElementTree as ET
try:
    root = ET.parse(sys.argv[1]).getroot()
except Exception:
    sys.exit(0)
texts = [n.get("text") or "" for n in root.iter("node")]
anchor = False
codes = []
for text in texts:
    if "Pair with a code" in text:
        anchor = True
        continue
    if anchor and re.fullmatch(r"[A-HJ-NP-Z2-9]{8}", text):
        codes.append(text)
        break
if not codes:
    codes = [t for t in texts if re.fullmatch(r"[A-HJ-NP-Z2-9]{8}", t)]
print("\n".join(dict.fromkeys(codes)))
PY
)"
    if [ -n "$CODE" ]; then break; fi
    d_shell input swipe 540 1800 540 900 300 >/dev/null 2>&1 || true
    sleep 1
  done
else
  python3 - "$HDC" "$SERIAL" "$TMP" <<'PY' >"$TMP/hdc_code.txt" || true
import json, re, subprocess, sys
hdc, serial, tmp = sys.argv[1:4]
def run(*args):
    cmd = [hdc] + (["-t", serial] if serial else []) + list(args)
    return subprocess.run(cmd, text=True, capture_output=True).stdout
run("shell", "uitest dumpLayout -p /data/local/tmp/e2e_ui.json")
run("file", "recv", "/data/local/tmp/e2e_ui.json", f"{tmp}/ui.json")
try:
    data = json.load(open(f"{tmp}/ui.json"))
except Exception:
    sys.exit(0)
def nodes(obj):
    if isinstance(obj, dict):
        attrs = obj.get("attributes") if isinstance(obj.get("attributes"), dict) else obj
        yield attrs
        for value in obj.values():
            yield from nodes(value)
    elif isinstance(obj, list):
        for item in obj:
            yield from nodes(item)
texts = [str(attrs.get("text") or attrs.get("content") or "") for attrs in nodes(data)]
for text in texts:
    if re.fullmatch(r"[A-HJ-NP-Z2-9]{8}", text):
        print(text)
        break
PY
  CODE="$(tr -d '\n' <"$TMP/hdc_code.txt")"
fi
if [ -n "$CODE" ]; then
  pass "pairing code read from UI: $CODE"
else
  warn "could not read an 8-char pairing code from the UI"
  [ -f "$TMP/ui.xml" ] && head -c 2000 "$TMP/ui.xml" | sed 's/^/  /' || true
  [ -f "$TMP/hdc_code.txt" ] && cat "$TMP/hdc_code.txt" || true
  fail "could not find pairing code in app UI"
fi

if [ -z "$PHONE_NAME" ]; then
  if [ "$TRANSPORT" = adb ]; then
    PHONE_NAME="$(d_shell settings get global device_name 2>/dev/null | tr -d '\r' || true)"
    [ "$PHONE_NAME" = "null" ] && PHONE_NAME=""
    [ -n "$PHONE_NAME" ] || PHONE_NAME="$(d_shell getprop ro.product.model 2>/dev/null | tr -d '\r' || true)"
  fi
  [ -n "$PHONE_NAME" ] || PHONE_NAME="Local E2E Phone"
fi
echo "  phone label: $PHONE_NAME"

# ── 4. Start local dai (./scripts/dev.sh web) ───────────────────────────────
info "start local dai web"
if [ "$START_DAI_WEB" = 1 ]; then
  [ -x "$DAI_DIR/scripts/dev.sh" ] || fail "missing $DAI_DIR/scripts/dev.sh"
  ( cd "$DAI_DIR" && ./scripts/dev.sh web ) >"$TMP/dai-dev-web.log" 2>&1 || {
    tail -80 "$TMP/dai-dev-web.log" | sed 's/^/  /'
    fail "../dai/scripts/dev.sh web failed (log: $TMP/dai-dev-web.log)"
  }
  tail -14 "$TMP/dai-dev-web.log" | sed 's/^/  /'
else
  echo "  skipped (START_DAI_WEB=0)"
fi
ready=0
for _ in $(seq 1 60); do
  if curl -fsS --max-time 2 "$DAI_URL/healthz" >/dev/null 2>&1 && curl -fsS --max-time 2 "$WEB_URL/" >/dev/null 2>&1; then ready=1; break; fi
  sleep 1
done
[ "$ready" = 1 ] || fail "local dai/web not ready at $DAI_URL and $WEB_URL"
pass "local dai web ready at $WEB_URL"

# ── 5. Pair through local web and verify with local dai API ─────────────────
info "run Playwright local pairing spec"
PW="$DAI_DIR/e2e/node_modules/.bin/playwright"
if [ ! -x "$PW" ]; then
  ( cd "$DAI_DIR/e2e" && npm install --no-audit --no-fund >/dev/null 2>&1 ) || true
fi
[ -x "$PW" ] || fail "missing Playwright at $PW (cd $DAI_DIR/e2e && npm install)"
(
  cd "$DAI_DIR/e2e" &&
    APP_URL="$WEB_URL" \
    E2E_DAI_URL="$DAI_URL" \
    MOBILE_PAIR_BASE_URL="$BASE" \
    MOBILE_PAIR_CODE="$CODE" \
    MOBILE_PAIR_NAME="$PHONE_NAME" \
    "$PW" test playwright/tests/mobile-pair-device.spec.ts --project=mobile --workers=1 --retries=0 --reporter=list
) 2>&1 | tee "$TMP/playwright.log"
PW_STATUS=${PIPESTATUS[0]}
if [ "$PW_STATUS" != 0 ]; then
  fail "Playwright pairing spec failed (log: $TMP/playwright.log)"
fi

pass "local dai paired with ${PHONE_NAME} (${BASE}) and verified the cell phone"
printf '\n\033[32mE2E PASSED\033[0m\n'
