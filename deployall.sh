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
#   ./deployall.sh --commit        # commit the working tree before the release tag
#   ./deployall.sh 1.2.3           # explicit release tag version (v1.2.3 also accepted)
#
# Release builds create an annotated vX.Y.Z tag before building and push it
# after both uploads succeed, mirroring ../wallet/deploy/deploy.sh. Tags are
# fetched from origin first; an unpushed tag on HEAD is reused, otherwise the
# patch of the highest vX.Y.Z tag is bumped, and an existing local or remote tag
# is never overwritten. --skip-build requires an existing tag on HEAD (or an
# explicit VERSION matching it). Debug builds do not create or push a tag.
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
IS_RELEASE=1
SKIP_BUILD=0
COMMIT=0
VERSION="${VERSION:-}"
APK_ARGS=()
HAP_ARGS=()

for a in "$@"; do
  case "$a" in
    --apk-only) HAP=0 ;;
    --hap-only) APK=0 ;;
    --release) APK_ARGS+=("$a"); HAP_ARGS+=("$a"); BUILD_TYPE_SET=1; IS_RELEASE=1 ;;
    --debug) APK_ARGS+=("$a"); HAP_ARGS+=("$a"); BUILD_TYPE_SET=1; IS_RELEASE=0 ;;
    --skip-build) APK_ARGS+=("$a"); HAP_ARGS+=("$a"); SKIP_BUILD=1 ;;
    --commit) COMMIT=1 ;;
    v[0-9]*|[0-9]*) VERSION="${a#v}" ;;
    --foss|--gms|--fdroid|--gradle-only) APK_ARGS+=("$a") ;;
    -h|--help) sed -n '2,/^set -euo pipefail$/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown arg: $a (see --help)" >&2; exit 1 ;;
  esac
done
if [ "$COMMIT" -eq 1 ] && [ "$SKIP_BUILD" -eq 1 ]; then
  echo "--commit cannot be combined with --skip-build" >&2
  exit 1
fi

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

[ -f "$ROOT/scripts/release-tag.sh" ] || { echo "missing scripts/release-tag.sh" >&2; exit 1; }
# shellcheck disable=SC1091
source "$ROOT/scripts/release-tag.sh"

TAG_TO_PUSH=""
if [ "$IS_RELEASE" -eq 1 ]; then
  if [ "$SKIP_BUILD" -eq 1 ]; then
    HEAD_VERSION="$(release_head_version)"
    if [ -n "$VERSION" ]; then
      VERSION="${VERSION#v}"
      release_validate_version "$VERSION"
      TAG="v$VERSION"
      [ "$(git rev-list -n 1 "refs/tags/$TAG" 2>/dev/null || true)" = "$(git rev-parse HEAD)" ] \
        || release_die "release --skip-build requires tag $TAG on HEAD — build without --skip-build first"
    elif [ -n "$HEAD_VERSION" ]; then
      VERSION="$HEAD_VERSION"
      TAG="v$VERSION"
    else
      release_die "release --skip-build requires a vX.Y.Z tag on HEAD or VERSION=<x.y.z> — refusing to upload an untagged release"
    fi
    [ -z "$(git status --porcelain)" ] \
      || release_die "working tree is dirty — commit it before a release upload"
    TAG_TO_PUSH="$TAG"
    echo "deployall: release tag $TAG_TO_PUSH (existing at HEAD)"
  else
    release_fetch_tags
    VERSION="$(release_resolve_version "$VERSION")"
    if [ "$COMMIT" -eq 1 ] && [ -n "$(git status --porcelain)" ]; then
      echo "deployall: committing working tree for release $VERSION"
      git add -A && git commit -q -m "release $VERSION"
    fi
    TAG="$(release_prepare_tag "$VERSION")"
    TAG_TO_PUSH="$TAG"
    echo "deployall: release tag $TAG_TO_PUSH"
  fi
  export VERSION
  export MCP_RELEASE_TAG_MANAGED=1
fi

run() { printf '\n\033[1;36m=== %s ===\033[0m\n' "$*"; "$@"; }

if [ "$APK" -eq 1 ]; then
  run "$ROOT/deploy.apk.sh" ${APK_ARGS[@]+"${APK_ARGS[@]}"}
fi
if [ "$HAP" -eq 1 ]; then
  run "$ROOT/deploy.happ.sh" ${HAP_ARGS[@]+"${HAP_ARGS[@]}"}
fi

if [ -n "$TAG_TO_PUSH" ]; then
  release_push_tag "$TAG_TO_PUSH"
fi

printf '\n\033[0;32mdeployall: done.\033[0m\n'
