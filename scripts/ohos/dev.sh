#!/usr/bin/env bash
# hdc helpers for the HarmonyOS app.
# Usage: scripts/ohos/dev.sh devices|install [hap]|start|stop|uninstall|logs [pattern]|clear|dump|pid|shell ...
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
BUNDLE=${BUNDLE:-com.danielealbano.androidremotecontrolmcp}
ABILITY=${ABILITY:-EntryAbility}
HAP=${HAP:-$ROOT/ohos/entry/build/default/outputs/default/entry-default-signed.hap}
export PATH="$HOME/ohos-sdk/sdk7/toolchains:$HOME/ohos-sdk/sdk/toolchains:$HOME/ohos-sdk/hmos26/command-line-tools/sdk/default/openharmony/toolchains:$PATH"

command -v hdc >/dev/null || { echo "hdc not found" >&2; exit 1; }
hdc_() { if [[ -n ${DEVICE:-} ]]; then hdc -t "$DEVICE" "$@"; else hdc "$@"; fi; }

cmd=${1:-devices}
shift || true
case "$cmd" in
  devices|list) hdc_ list targets -v ;;
  install) hap=${1:-$HAP}; [[ -f $hap ]] || { echo "no hap at $hap" >&2; exit 1; }; hdc_ install -r "$hap" ;;
  start) hdc_ shell aa start -a "$ABILITY" -b "$BUNDLE" ;;
  stop|force-stop) hdc_ shell aa force-stop "$BUNDLE" ;;
  uninstall) hdc_ uninstall "$BUNDLE" ;;
  logs) pattern=${1:-MobileMCP|MCP|Accessibility}; hdc_ hilog | grep -iE "$pattern" ;;
  clear) hdc_ shell hilog -r ;;
  dump) hdc_ shell bm dump -n "$BUNDLE" | head -100 ;;
  pid) hdc_ shell pidof "$BUNDLE" || echo '(not running)' ;;
  shell) hdc_ shell "$@" ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
