#!/usr/bin/env bash
# Build the native ohos/ HarmonyOS HAP without invoking Android Gradle.
# Optionally signs the HAP when SIGN_TOOL, KEYSTORE, KEY_ALIAS, KEY_PASSWORD,
# KEYSTORE_PASSWORD, APP_CERT and PROFILE are provided.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
MODE=${1:-debug}
SDK_ROOT=${OHOS_SDK_ROOT:-$HOME/ohos-sdk/hmos26/command-line-tools}
export DEVECO_SDK_HOME=${DEVECO_SDK_HOME:-$SDK_ROOT/sdk}
export HOS_SDK_HOME=${HOS_SDK_HOME:-$SDK_ROOT/sdk}
export OHOS_SDK_HOME=${OHOS_SDK_HOME:-$SDK_ROOT/sdk}
export PATH="$SDK_ROOT/bin:$SDK_ROOT/tool/node/bin:$HOME/ohos-sdk/sdk7/toolchains:$PATH"

ensure_compatible_hvigor() {
  local config="$SDK_ROOT/hvigor/hvigor-ohos-plugin/node_modules/@ohos/hos-sdkmanager-common/build/res/hos-config.json"
  if [ ! -f "$config" ] || grep -q '"26\.0\.1"' "$config"; then
    echo "$SDK_ROOT/bin/hvigorw"
    return 0
  fi
  local cache="${XDG_CACHE_HOME:-$HOME/.cache}/mobileagent-hvigor-26.0.1"
  local cached_config="$cache/hvigor-ohos-plugin/node_modules/@ohos/hos-sdkmanager-common/build/res/hos-config.json"
  if [ ! -f "$cached_config" ]; then
    mkdir -p "$cache"
    cp -a "$SDK_ROOT/hvigor/." "$cache/"
  fi
  python3 - "$cached_config" <<'PY'
import json
import sys
path = sys.argv[1]
with open(path, 'r', encoding='utf-8') as fh:
    data = json.load(fh)
version_map = data.get('osVersionMapper')
if isinstance(version_map, dict):
    version_map['26.0.1'] = '26.0.1'
for key in ('osNameMapper', 'pathVersionMapper'):
    table = data.get(key)
    if isinstance(table, dict) and '26.0.0' in table:
        table['26.0.1'] = table['26.0.0']
with open(path, 'w', encoding='utf-8') as fh:
    json.dump(data, fh, indent=2)
PY
  echo "$cache/bin/hvigorw"
}

HVIGORW=${HVIGORW:-$(ensure_compatible_hvigor)}
if [ ! -x "$HVIGORW" ]; then
  echo "hvigorw not executable: $HVIGORW" >&2
  exit 1
fi

cd "$ROOT/ohos"
"$HVIGORW" assembleHap --mode module -p product=default -p module=entry@default \
  -p buildMode="$MODE" --no-daemon

UNSIGNED="$ROOT/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap"
SIGNED="$ROOT/ohos/entry/build/default/outputs/default/entry-default-signed.hap"
if [ -n "${SIGN_TOOL:-}" ] && [ -n "${KEYSTORE:-}" ]; then
  : "${KEY_ALIAS:?KEY_ALIAS is required for signing}"
  : "${KEY_PASSWORD:?KEY_PASSWORD is required for signing}"
  : "${KEYSTORE_PASSWORD:?KEYSTORE_PASSWORD is required for signing}"
  : "${APP_CERT:?APP_CERT is required for signing}"
  : "${PROFILE:?PROFILE is required for signing}"
  [ -f "$UNSIGNED" ] || { echo "missing $UNSIGNED" >&2; exit 1; }
  rm -f "$SIGNED"
  java -jar "$SIGN_TOOL" sign-app -mode localSign \
    -keystoreFile "$KEYSTORE" -keyAlias "$KEY_ALIAS" \
    -keyPwd "$KEY_PASSWORD" -keystorePwd "$KEYSTORE_PASSWORD" \
    -appCertFile "$APP_CERT" -profileFile "$PROFILE" \
    -inFile "$UNSIGNED" -outFile "$SIGNED" -signAlg SHA256withECDSA
  echo "Signed HAP: $SIGNED"
fi
