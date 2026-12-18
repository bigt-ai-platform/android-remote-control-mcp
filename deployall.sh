#!/usr/bin/env bash
# deployall.sh — build and publish both MobileMCP artifacts to S3:
# the Android APK (deploy.apk.sh) and the HarmonyOS HAP (deploy.happ.sh).
#
#   ./deployall.sh                 # signed release APK + HAP, publish both to S3
#   ./deployall.sh --debug         # debug APK + debug HAP
#   ./deployall.sh --apk-only      # Android artifact only
#   ./deployall.sh --hap-only      # HarmonyOS artifact only
#   ./deployall.sh --skip-build    # upload the artifacts already built
#   ./deployall.sh --foss          # pass through to deploy.apk.sh
#   ./deployall.sh --gms           # pass through to deploy.apk.sh
#   ./deployall.sh --gradle-only   # skip native cross-compile for the APK
#   ./deployall.sh --fdroid        # publish the F-Droid repo too
#
# Run ./deploy.apk.sh --help and ./deploy.happ.sh --help for the full option
# sets. S3 credentials are taken from the environment; if they are unset they
# are loaded from deploy/env/.env.europa, falling back to
# ../dai/deploy/env/.env.europa (credentials only, never endpoint/bucket).
set -euo pipefail
exec </dev/null

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

APK=1
HAP=1
BUILD_TYPE_SET=0
APK_ARGS=()
HAP_ARGS=()

for a in "$@"; do
  case "$a" in
    --apk-only) HAP=0 ;;
    --hap-only) APK=0 ;;
    --release) APK_ARGS+=("$a"); HAP_ARGS+=("$a"); BUILD_TYPE_SET=1 ;;
    --debug) APK_ARGS+=("$a"); HAP_ARGS+=("$a"); BUILD_TYPE_SET=1 ;;
    --skip-build) APK_ARGS+=("$a"); HAP_ARGS+=("$a") ;;
    --foss|--gms|--fdroid|--gradle-only) APK_ARGS+=("$a") ;;
    -h|--help) sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $a (see --help)" >&2; exit 1 ;;
  esac
done

[ -x "$ROOT/deploy.apk.sh" ] || { echo "missing executable deploy.apk.sh" >&2; exit 1; }
[ -x "$ROOT/deploy.happ.sh" ] || { echo "missing executable deploy.happ.sh" >&2; exit 1; }

if [ "$BUILD_TYPE_SET" -eq 0 ]; then
  APK_ARGS+=("--release")
  HAP_ARGS+=("--release")
fi

if [ -z "${S3_ACCESS_KEY:-}" ] || [ -z "${S3_SECRET_KEY:-}" ]; then
  for f in "$ROOT/deploy/env/.env.europa" "$ROOT/../dai/deploy/env/.env.europa"; do
    if [ -f "$f" ]; then
      S3_ACCESS_KEY="$(sed -n 's/^S3_ACCESS_KEY=//p' "$f" | head -1)"
      S3_SECRET_KEY="$(sed -n 's/^S3_SECRET_KEY=//p' "$f" | head -1)"
      export S3_ACCESS_KEY S3_SECRET_KEY
      break
    fi
  done
fi
: "${S3_ACCESS_KEY:?set S3_ACCESS_KEY or provide deploy/env/.env.europa}"
: "${S3_SECRET_KEY:?set S3_SECRET_KEY or provide deploy/env/.env.europa}"

run() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; "$@"; }

if [ "$APK" -eq 1 ]; then
  run "$ROOT/deploy.apk.sh" ${APK_ARGS[@]+"${APK_ARGS[@]}"}
fi
if [ "$HAP" -eq 1 ]; then
  run "$ROOT/deploy.happ.sh" ${HAP_ARGS[@]+"${HAP_ARGS[@]}"}
fi

printf '\n\033[0;32mdeployall: done.\033[0m\n'
