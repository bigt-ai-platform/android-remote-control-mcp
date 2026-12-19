#!/usr/bin/env bash
# deploy.happ.sh — build, sign and publish the MobileMCP HarmonyOS HAP to S3.
#
#   ./deploy.happ.sh                      # debug HAP, upload to S3 (default)
#   ./deploy.happ.sh --release            # release-mode HAP
#   ./deploy.happ.sh --skip-build         # reuse the existing signed HAP
#   ./deploy.happ.sh --no-upload          # build/sign/stage + manifest only
#   ./deploy.happ.sh --commit             # commit the working tree before the release tag
#   ./deploy.happ.sh 1.2.3                # explicit release tag version (v1.2.3 also accepted)
#
# Release builds create an annotated vX.Y.Z git tag before building, mirroring
# ../wallet/deploy/deploy.sh. Tags are refreshed from origin first; an unpushed
# tag on HEAD is reused, otherwise the patch of the highest vX.Y.Z tag is bumped,
# and an existing tag on another commit or on origin is not overwritten. The tag
# is pushed after a successful upload, unless deployall.sh owns the release tag
# and pushes it after both artifacts finish; --no-upload leaves the tag local.
# Debug builds do not create a tag.
#
# Env:
#   S3_ENDPOINT       MinIO endpoint (default https://s3.bigt.ai)
#   S3_ACCESS_KEY / S3_SECRET_KEY (required for upload)
#   S3_BUCKET         shared release bucket (default apps)
#   HAP_S3_PREFIX     object prefix for HAP artifacts (default android-remote-control-mcp/hap)
#   OUT_DIR           local artifact dir (default ./out)
#   PUBLIC_BASE_URL   public base for manifest URLs (default $S3_ENDPOINT/$S3_BUCKET)
#   MANDATORY         true to mark the build mandatory in the manifest (default false)
#   MC_IMAGE          minio client image (default ghcr.io/bigt-ai-platform/mc:latest)
#   CLT               HarmonyOS command-line tools root
#                     (default ~/ohos-sdk/hmos26/command-line-tools)
#   SIGN_TOOL         hap-sign-tool.jar (default $CLT/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar)
#   KEYSTORE          signing keystore (default ~/dai-sign/dai-debug.p12)
#   KEY_ALIAS         key alias (default dai)
#   KEY_PASSWORD      key password (default contents of ~/dai-sign/pw.txt)
#   KEYSTORE_PASSWORD keystore password (default $KEY_PASSWORD)
#   APP_CERT          signing certificate (default ~/dai-sign/dai-debug.cer)
#   PROFILE           HarmonyOS provisioning profile
#                     (default ~/mobileagent-sign/mobileagent-debug.p7b)
#   BUNDLE            expected bundleName (default com.danielealbano.androidremotecontrolmcp)
#
# The signed HAP is copied to out/MobileAgent-<type>-<git-sha>.hap and uploaded
# together with out/MobileAgent.hap and
# out/mobile-agent-hap-<type>-latest.json.
set -euo pipefail
exec </dev/null

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

BUILD_TYPE="debug"
SKIP_BUILD=0
UPLOAD=1
COMMIT=0
VERSION="${VERSION:-}"

for a in "$@"; do
  case "$a" in
    --release) BUILD_TYPE="release" ;;
    --debug) BUILD_TYPE="debug" ;;
    --skip-build) SKIP_BUILD=1 ;;
    --no-upload) UPLOAD=0 ;;
    --commit) COMMIT=1 ;;
    v[0-9]*|[0-9]*) VERSION="${a#v}" ;;
    --help|-h) sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $a (see --help)" >&2; exit 1 ;;
  esac
done

if [ "$COMMIT" -eq 1 ] && [ "$SKIP_BUILD" -eq 1 ]; then
  echo "--commit cannot be combined with --skip-build" >&2
  exit 1
fi

S3_ENDPOINT="${S3_ENDPOINT:-https://s3.bigt.ai}"
S3_BUCKET="${S3_BUCKET:-apps}"
HAP_S3_PREFIX="${HAP_S3_PREFIX:-android-remote-control-mcp/hap}"
HAP_S3_KEY_PREFIX="${HAP_S3_PREFIX:+$HAP_S3_PREFIX/}"
OUT_DIR="${OUT_DIR:-$ROOT/out}"
PUBLIC_BASE_URL="${PUBLIC_BASE_URL:-${S3_ENDPOINT%/}/$S3_BUCKET}"
MC_IMAGE="${MC_IMAGE:-ghcr.io/bigt-ai-platform/mc:latest}"
BUNDLE="${BUNDLE:-com.danielealbano.androidremotecontrolmcp}"

CLT="${CLT:-$HOME/ohos-sdk/hmos26/command-line-tools}"
SIGN_TOOL="${SIGN_TOOL:-$CLT/sdk/default/openharmony/toolchains/lib/hap-sign-tool.jar}"
KEYSTORE="${KEYSTORE:-$HOME/dai-sign/dai-debug.p12}"
KEY_ALIAS="${KEY_ALIAS:-dai}"
APP_CERT="${APP_CERT:-$HOME/dai-sign/dai-debug.cer}"
PROFILE="${PROFILE:-$HOME/mobileagent-sign/mobileagent-debug.p7b}"
if [ -z "${KEY_PASSWORD:-}" ] && [ -f "$HOME/dai-sign/pw.txt" ]; then
  KEY_PASSWORD="$(tr -d '\r\n' < "$HOME/dai-sign/pw.txt")"
fi
KEYSTORE_PASSWORD="${KEYSTORE_PASSWORD:-${KEY_PASSWORD:-}}"

for var in SIGN_TOOL KEYSTORE KEY_ALIAS KEY_PASSWORD KEYSTORE_PASSWORD APP_CERT PROFILE; do
  [ -n "${!var:-}" ] || { echo "missing $var (see header or ~/dai-sign, ~/mobileagent-sign)" >&2; exit 1; }
done
for f in "$SIGN_TOOL" "$KEYSTORE" "$APP_CERT" "$PROFILE"; do
  [ -f "$f" ] || { echo "not found: $f" >&2; exit 1; }
done

if [ "$UPLOAD" -eq 1 ]; then
  : "${S3_ACCESS_KEY:?set S3_ACCESS_KEY}"
  : "${S3_SECRET_KEY:?set S3_SECRET_KEY}"
  if ! command -v docker >/dev/null 2>&1; then
    echo "docker is required for the S3 upload (or pass --no-upload)" >&2
    exit 1
  fi
  mc_pull() {
    if command -v timeout >/dev/null 2>&1; then
      timeout --kill-after=10 "${MC_PULL_TIMEOUT:-120}" docker pull "$1" >/dev/null 2>&1 || true
    else
      docker pull "$1" >/dev/null 2>&1 || true
    fi
  }
  if ! docker image inspect "$MC_IMAGE" >/dev/null 2>&1; then
    mc_pull "$MC_IMAGE"
  fi
  if ! docker image inspect "$MC_IMAGE" >/dev/null 2>&1; then
    for alt in "quay.io/minio/minio:latest" "ghcr.io/bigt-ai-platform/minio:latest"; do
      docker image inspect "$alt" >/dev/null 2>&1 || mc_pull "$alt"
      if docker image inspect "$alt" >/dev/null 2>&1; then
        echo "mc image $MC_IMAGE unavailable — using $alt (bundles mc)" >&2
        MC_IMAGE="$alt"
        break
      fi
    done
  fi
  docker image inspect "$MC_IMAGE" >/dev/null 2>&1 || { echo "no minio/mc image available ($MC_IMAGE)" >&2; exit 1; }
fi

UNSIGNED_HAP="$ROOT/ohos/entry/build/default/outputs/default/entry-default-unsigned.hap"
SIGNED_HAP="$ROOT/ohos/entry/build/default/outputs/default/entry-default-signed.hap"

[ -f "$ROOT/scripts/release-tag.sh" ] || { echo "missing scripts/release-tag.sh" >&2; exit 1; }
# shellcheck disable=SC1091
source "$ROOT/scripts/release-tag.sh"

TAG_TO_PUSH=""
if [ "$BUILD_TYPE" = release ]; then
  if [ "$SKIP_BUILD" -eq 0 ]; then
    if [ "${MCP_RELEASE_TAG_MANAGED:-0}" = "1" ]; then
      [ -n "$VERSION" ] || { echo "VERSION is required when deployall manages the release tag" >&2; exit 1; }
      VERSION="${VERSION#v}"
      release_validate_version "$VERSION"
      TAG="v$VERSION"
      [ "$(git rev-list -n 1 "refs/tags/$TAG" 2>/dev/null || true)" = "$(git rev-parse HEAD)" ] \
        || { echo "release tag $TAG is not on HEAD — deployall must create it before building" >&2; exit 1; }
      echo "version tag: $TAG (managed by deployall)"
    else
      release_fetch_tags
      VERSION="$(release_resolve_version "$VERSION")"
      if [ "$COMMIT" -eq 1 ] && [ -n "$(git status --porcelain)" ]; then
        echo "deploy.happ: committing working tree for release $VERSION"
        git add -A && git commit -q -m "release $VERSION"
      fi
      TAG="$(release_prepare_tag "$VERSION")"
      TAG_TO_PUSH="$TAG"
      echo "version tag: $TAG_TO_PUSH"
    fi
  else
    HEAD_VERSION="$(release_head_version)"
    if [ -n "$VERSION" ]; then
      VERSION="${VERSION#v}"
      release_validate_version "$VERSION"
      TAG="v$VERSION"
      [ "$(git rev-list -n 1 "refs/tags/$TAG" 2>/dev/null || true)" = "$(git rev-parse HEAD)" ] \
        || { echo "release tag $TAG is not on HEAD — build without --skip-build first" >&2; exit 1; }
    elif [ -n "$HEAD_VERSION" ]; then
      VERSION="$HEAD_VERSION"
      TAG="v$VERSION"
    else
      echo "warning: no vX.Y.Z tag on HEAD; --skip-build release upload will not create or push a tag" >&2
      TAG=""
    fi
    if [ -n "$TAG" ]; then
      if [ "${MCP_RELEASE_TAG_MANAGED:-0}" != "1" ]; then
        TAG_TO_PUSH="$TAG"
      fi
      echo "version tag: $TAG (existing at HEAD)"
    fi
  fi
  if [ -n "${VERSION:-}" ]; then
    export VERSION
  fi
fi

if [ "$SKIP_BUILD" -eq 0 ]; then
  if [ ! -f "$ROOT/ohos/entry/libs/arm64-v8a/libtunnels.so" ]; then
    echo "building native HarmonyOS tunnel library (missing libtunnels.so)…"
    "$ROOT/scripts/ohos/build_native_tunnels.sh"
  fi
  export SIGN_TOOL KEYSTORE KEY_ALIAS KEY_PASSWORD KEYSTORE_PASSWORD APP_CERT PROFILE
  "$ROOT/scripts/ohos/build_hap.sh" "$BUILD_TYPE"
fi

if [ ! -f "$SIGNED_HAP" ]; then
  if [ -f "$UNSIGNED_HAP" ]; then
    echo "signing existing unsigned HAP…"
    rm -f "$SIGNED_HAP"
    java -jar "$SIGN_TOOL" sign-app -mode localSign \
      -keystoreFile "$KEYSTORE" -keyAlias "$KEY_ALIAS" \
      -keyPwd "$KEY_PASSWORD" -keystorePwd "$KEYSTORE_PASSWORD" \
      -appCertFile "$APP_CERT" -profileFile "$PROFILE" \
      -inFile "$UNSIGNED_HAP" -outFile "$SIGNED_HAP" -signAlg SHA256withECDSA
  else
    echo "missing $SIGNED_HAP (run without --skip-build first)" >&2
    exit 1
  fi
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/mobilemcp-hap.XXXXXX")"
cleanup() { rm -rf "$TMP_DIR"; }
trap cleanup EXIT INT TERM

echo "verifying HAP signature…"
java -jar "$SIGN_TOOL" verify-app -inFile "$SIGNED_HAP" \
  -outCertChain "$TMP_DIR/cert-chain.cer" -outProfile "$TMP_DIR/profile.p7b" >/dev/null
PACK_INFO="$(unzip -p "$SIGNED_HAP" pack.info)"
EMBEDDED="$(printf '%s' "$PACK_INFO" | python3 -c '
import json, sys
pack = json.load(sys.stdin)
app = pack.get("summary", {}).get("app")
if not app:
    raise SystemExit("pack.info has no summary.app")
v = app.get("version", {})
print(app.get("bundleName", ""), v.get("code", ""), v.get("name", ""))
')"
read -r EMBEDDED_BUNDLE EMBEDDED_CODE EMBEDDED_VERSION <<< "$EMBEDDED"
[ "$EMBEDDED_BUNDLE" = "$BUNDLE" ] || {
  echo "refusing: embedded bundleName '$EMBEDDED_BUNDLE' != expected '$BUNDLE'" >&2
  exit 1
}
[ -n "$EMBEDDED_VERSION" ] && [ -n "$EMBEDDED_CODE" ] || {
  echo "refusing: cannot read version from embedded pack.info" >&2
  exit 1
}
VERSION_NAME="$EMBEDDED_VERSION"
VERSION_CODE="$EMBEDDED_CODE"
echo "version: $VERSION_NAME (code $VERSION_CODE, bundle $EMBEDDED_BUNDLE)"

SHA="$(git rev-parse --short HEAD)"
NAME="MobileAgent-$BUILD_TYPE-$SHA.hap"
ALIAS="MobileAgent.hap"
MANIFEST="mobile-agent-hap-$BUILD_TYPE-latest.json"
OUT_HAP="$OUT_DIR/$NAME"
mkdir -p "$OUT_DIR"
cp -f "$SIGNED_HAP" "$OUT_HAP"
HAP_SHA="$(sha256sum "$OUT_HAP" | awk '{print $1}')"
echo "$HAP_SHA  $OUT_HAP"

SOURCE_COMMIT="$(git rev-parse HEAD)"
SOURCE_DIRTY=0
[ -n "$(git status --porcelain)" ] && SOURCE_DIRTY=1
HAP_SHA="$HAP_SHA" SOURCE_COMMIT="$SOURCE_COMMIT" SOURCE_DIRTY="$SOURCE_DIRTY" \
  VERSION_NAME="$VERSION_NAME" VERSION_CODE="$VERSION_CODE" BUILD_TYPE="$BUILD_TYPE" \
  BUNDLE="$EMBEDDED_BUNDLE" HAP_NAME="$NAME" META="$OUT_DIR/hap-build.json" python3 -c '
import json, os, datetime
e = os.environ
record = {
    "sourceCommit": e["SOURCE_COMMIT"],
    "sourceDirty": e["SOURCE_DIRTY"] == "1",
    "versionName": e["VERSION_NAME"],
    "versionCode": int(e["VERSION_CODE"]),
    "buildType": e["BUILD_TYPE"],
    "bundleName": e["BUNDLE"],
    "hap": e["HAP_NAME"],
    "sha256": e["HAP_SHA"],
    "builtAt": datetime.datetime.now(datetime.timezone.utc).isoformat().replace("+00:00", "Z"),
}
with open(e["META"], "w", encoding="utf-8") as fh:
    json.dump(record, fh, indent=2)
    fh.write("\n")
'

MANDATORY_JSON="false"
[ "${MANDATORY:-false}" = "true" ] && MANDATORY_JSON="true"
HAP_VERSION_NAME="$VERSION_NAME" HAP_VERSION_CODE="$VERSION_CODE" \
  HAP_URL="${PUBLIC_BASE_URL%/}/${HAP_S3_KEY_PREFIX}${NAME}" HAP_SHA="$HAP_SHA" \
  MANDATORY_JSON="$MANDATORY_JSON" MANIFEST_PATH="$OUT_DIR/$MANIFEST" python3 -c '
import json, os
e = os.environ
manifest = {
    "versionName": e["HAP_VERSION_NAME"],
    "versionCode": int(e["HAP_VERSION_CODE"]),
    "url": e["HAP_URL"],
    "sha256": e["HAP_SHA"],
    "mandatory": e["MANDATORY_JSON"] == "true",
}
with open(e["MANIFEST_PATH"], "w", encoding="utf-8") as fh:
    json.dump(manifest, fh, separators=(",", ":"))
    fh.write("\n")
'

if [ "$UPLOAD" -eq 1 ]; then
  docker run --rm \
    -e S3_ENDPOINT="$S3_ENDPOINT" -e S3_ACCESS_KEY="$S3_ACCESS_KEY" -e S3_SECRET_KEY="$S3_SECRET_KEY" \
    -e S3_BUCKET="$S3_BUCKET" -e S3_KEY_PREFIX="$HAP_S3_KEY_PREFIX" \
    -e NAME="$NAME" -e ALIAS="$ALIAS" -e MANIFEST="$MANIFEST" \
    -v "$OUT_DIR:/out:ro" --entrypoint /bin/sh "$MC_IMAGE" -c \
    'mc alias set up "$S3_ENDPOINT" "$S3_ACCESS_KEY" "$S3_SECRET_KEY" >/dev/null && \
     mc cp "/out/$NAME" "up/$S3_BUCKET/$S3_KEY_PREFIX$NAME" && \
     mc cp "/out/$NAME" "up/$S3_BUCKET/${S3_KEY_PREFIX}$ALIAS" && \
     mc cp "/out/$MANIFEST" "up/$S3_BUCKET/$S3_KEY_PREFIX$MANIFEST"' \
    || { echo "upload failed — check S3_* creds / MC_IMAGE ($MC_IMAGE)" >&2; exit 1; }
  echo "uploaded: ${PUBLIC_BASE_URL%/}/${HAP_S3_KEY_PREFIX}$NAME"
  echo "uploaded: ${PUBLIC_BASE_URL%/}/${HAP_S3_KEY_PREFIX}$ALIAS"
  echo "manifest: ${PUBLIC_BASE_URL%/}/${HAP_S3_KEY_PREFIX}$MANIFEST ($VERSION_NAME / code $VERSION_CODE)"
else
  echo "staged: $OUT_HAP"
  echo "manifest: $OUT_DIR/$MANIFEST"
fi

if [ -n "$TAG_TO_PUSH" ]; then
  if [ "$UPLOAD" -eq 1 ]; then
    release_push_tag "$TAG_TO_PUSH"
  else
    echo "release tag: $TAG_TO_PUSH (local only; not pushed because --no-upload)"
  fi
fi
