#!/usr/bin/env bash
# Shared release tag helpers for deployall.sh, deploy.apk.sh and deploy.happ.sh.
# Mirrors ../wallet/deploy/deploy.sh and ../wallet/deployall.sh:
#   - refresh tags from origin and fail loudly when that cannot be verified
#   - reuse a local, unpushed vX.Y.Z tag on HEAD; once HEAD's tag is on origin,
#     bump the highest tag's patch like a new release
#   - reject a version whose tag already exists locally on another commit or on origin
#   - require a clean tree before creating a tag (callers can commit first with --commit)
#   - create an annotated tag before building and push it only after a successful upload
#
# Source from a script that has already set ROOT to the repository root:
#   source "$ROOT/scripts/release-tag.sh"
#
# Env:
#   VERSION             explicit release version (vX.Y.Z or X.Y.Z)
#   RELEASE_SKIP_FETCH  set to 1 to skip origin checks (local tests only)
#   RELEASE_TAG_PREFIX  tag message prefix (default MobileMCP)

release_die() {
  echo "release-tag: $*" >&2
  exit 1
}

release_fetch_tags() {
  if [ "${RELEASE_SKIP_FETCH:-0}" = "1" ]; then
    return 0
  fi
  git fetch --tags --force origin \
    || release_die "git fetch --tags --force origin failed — refusing to bump from possibly stale tags"
}

release_highest_version() {
  git tag --list 'v[0-9]*.[0-9]*.[0-9]*' \
    | sed 's/^v//' \
    | sort -V \
    | tail -1 \
    || true
}

release_head_version() {
  local tag=""
  tag="$(git tag --points-at HEAD --list 'v[0-9]*.[0-9]*.[0-9]*' | sort -V | tail -1 || true)"
  [ -n "$tag" ] || return 0
  printf '%s\n' "${tag#v}"
}

release_validate_version() {
  local version="$1"
  if ! [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    release_die "invalid release version '$version' (expected X.Y.Z or vX.Y.Z)"
  fi
}

release_next_version() {
  local current="$1"
  printf '%s\n' "$current" | awk -F. '{printf "%d.%d.%d", $1, $2, $3+1}'
}

release_resolve_version() {
  local explicit="${1:-${VERSION:-}}"
  local version=""
  if [ -n "$explicit" ]; then
    version="${explicit#v}"
    release_validate_version "$version"
  else
    version="$(release_head_version)"
    if [ -n "$version" ] && release_tag_exists_on_origin "v$version"; then
      # HEAD was already published; like ../wallet, a new deploy bumps the
      # patch instead of reusing a version that is already on origin.
      version=""
    fi
    if [ -z "$version" ]; then
      local current=""
      current="$(release_highest_version)"
      if [ -z "$current" ]; then
        current="$(sed -n 's/^VERSION_NAME=//p' "${ROOT:-.}/gradle.properties" 2>/dev/null | head -1 || true)"
      fi
      [ -n "$current" ] || current="0.0.0"
      release_validate_version "$current"
      version="$(release_next_version "$current")"
    fi
  fi
  printf '%s\n' "$version"
}

release_tag_exists_on_origin() {
  local tag="$1"
  local output=""
  local status=0
  if [ "${RELEASE_SKIP_FETCH:-0}" = "1" ]; then
    return 1
  fi
  set +e
  output="$(git ls-remote --exit-code --tags origin "refs/tags/$tag" 2>/dev/null)"
  status=$?
  set -e
  if [ "$status" -eq 0 ] && [ -n "$output" ]; then
    return 0
  fi
  if [ "$status" -ne 0 ] && [ "$status" -ne 2 ]; then
    release_die "could not check whether $tag exists on origin"
  fi
  return 1
}

release_prepare_tag() {
  local version="$1"
  local tag="v$version"
  local tag_commit=""

  [ -n "$version" ] || release_die "release version is empty"
  release_validate_version "$version"
  if [ -n "$(git status --porcelain)" ]; then
    release_die "working tree is dirty — commit it or pass --commit before creating $tag"
  fi

  if git rev-parse -q --verify "refs/tags/$tag" >/dev/null 2>&1; then
    tag_commit="$(git rev-list -n 1 "refs/tags/$tag")"
    [ "$tag_commit" = "$(git rev-parse HEAD)" ] \
      || release_die "tag $tag already exists on commit $tag_commit, HEAD is $(git rev-parse --short HEAD) — pass VERSION=<higher>"
    if release_tag_exists_on_origin "$tag"; then
      release_die "tag $tag already exists on origin — pass VERSION=<higher>"
    fi
    echo "release-tag: reusing local tag $tag at HEAD" >&2
    printf '%s\n' "$tag"
    return 0
  fi

  if release_tag_exists_on_origin "$tag"; then
    release_die "tag $tag already exists on origin — pass VERSION=<higher>"
  fi

  git tag -a "$tag" -m "${RELEASE_TAG_PREFIX:-MobileMCP} $version"
  echo "release-tag: created $tag on $(git rev-parse --short HEAD)" >&2
  printf '%s\n' "$tag"
}

release_push_tag() {
  local tag="$1"
  [ -n "$tag" ] || return 0
  if ! git push origin "$tag"; then
    release_die "artifacts uploaded, but pushing $tag failed — push it manually: git push origin $tag"
  fi
  echo "release-tag: pushed $tag"
}
