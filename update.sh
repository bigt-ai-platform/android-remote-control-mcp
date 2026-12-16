#!/usr/bin/env bash
#
# Sync this fork with danielealbano/android-remote-control-mcp:main.
#
# The branch is expected to be ahead of and/or behind upstream. By default this
# fetches upstream main, merges it into the current branch while preserving
# local commits, and pushes the current branch to origin.
#
# Usage:
#   ./update.sh              # merge upstream/main, then push current branch
#   ./update.sh --rebase     # rebase current branch onto upstream/main, then push
#   ./update.sh --no-push    # update locally only
#   ./update.sh --dry-run    # fetch and show divergence, do not merge/push
#
# Environment overrides:
#   UPSTREAM_URL=https://github.com/danielealbano/android-remote-control-mcp.git
#   UPSTREAM_REMOTE=upstream
#   UPSTREAM_BRANCH=main
#   ORIGIN_REMOTE=origin
set -euo pipefail

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/danielealbano/android-remote-control-mcp.git}"
UPSTREAM_REMOTE="${UPSTREAM_REMOTE:-upstream}"
UPSTREAM_BRANCH="${UPSTREAM_BRANCH:-main}"
ORIGIN_REMOTE="${ORIGIN_REMOTE:-origin}"

MODE=merge
PUSH=1
DRY_RUN=0

die() { echo "error: $*" >&2; exit 1; }
info() { echo "[update] $*"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --rebase) MODE=rebase; shift ;;
        --merge) MODE=merge; shift ;;
        --no-push) PUSH=0; shift ;;
        --dry-run) DRY_RUN=1; shift ;;
        -h|--help) sed -n '2,24p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) die "unknown option: $1 (try --help)" ;;
    esac
done

ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || die "not inside a git repository"
cd "$ROOT"

branch="$(git symbolic-ref --quiet --short HEAD || true)"
[ -n "$branch" ] || die "detached HEAD; check out a branch first"

if ! git diff --quiet || ! git diff --cached --quiet; then
    die "working tree has tracked/staged changes; commit or stash them first"
fi

if ! git remote get-url "$UPSTREAM_REMOTE" >/dev/null 2>&1; then
    info "adding remote $UPSTREAM_REMOTE -> $UPSTREAM_URL"
    [ "$DRY_RUN" -eq 1 ] || git remote add "$UPSTREAM_REMOTE" "$UPSTREAM_URL"
fi

if [ "$DRY_RUN" -eq 1 ]; then
    info "dry-run: would fetch $UPSTREAM_REMOTE --prune"
    target="$UPSTREAM_REMOTE/$UPSTREAM_BRANCH"
    if git rev-parse --verify --quiet "$target" >/dev/null; then
        ahead="$(git rev-list --count "$target"..HEAD)"
        behind="$(git rev-list --count HEAD.."$target")"
        info "current branch '$branch' is $ahead ahead and $behind behind $target ($MODE)"
    else
        info "dry-run: $target not yet fetched locally; run without --dry-run to update it"
    fi
    exit 0
fi

info "fetching $UPSTREAM_REMOTE (--prune)"
git fetch --prune "$UPSTREAM_REMOTE"

target="$UPSTREAM_REMOTE/$UPSTREAM_BRANCH"
git rev-parse --verify --quiet "$target" >/dev/null || die "missing $target after fetch"

ahead="$(git rev-list --count "$target"..HEAD)"
behind="$(git rev-list --count HEAD.."$target")"
info "current branch '$branch' is $ahead ahead and $behind behind $target ($MODE)"

if [ "$behind" -gt 0 ]; then
    if [ "$MODE" = rebase ]; then
        info "rebasing $branch onto $target"
        git rebase "$target"
    else
        info "merging $target into $branch"
        git merge --no-edit "$target"
    fi
else
    info "already contains all commits from $target"
fi

if [ "$PUSH" -eq 1 ]; then
    info "pushing $branch to $ORIGIN_REMOTE"
    git push "$ORIGIN_REMOTE" "$branch"
else
    info "skipping push (--no-push)"
fi

info "done: $branch is at $(git rev-parse --short HEAD)"
