#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
NATIVE_DIR="$ROOT/ohos/entry/src/main/cpp/native"
TUNNELS_DIR="$NATIVE_DIR/tunnels"
WRAPPER="$NATIVE_DIR/wrapper.c"
BUILD_DIR="$ROOT/ohos/entry/build/native-tunnels"
CLOUDFLARED_REPO="$ROOT/ohos/entry/build/native-cloudflared/cloudflared"
CLOUDFLARED_COMMIT="73fc76dfd2d2af8e9714d0b31fbb81b95e4f40df"
OUT_LIB_DIR="$ROOT/ohos/entry/libs/arm64-v8a"
OUT_LIB="$OUT_LIB_DIR/libtunnels.so"

OHOS_NATIVE="${OHOS_NATIVE:-$HOME/ohos-sdk/hmos26/command-line-tools/sdk/default/openharmony/native}"
if [ ! -x "$OHOS_NATIVE/llvm/bin/clang" ]; then
    echo "OHOS NDK clang not found at $OHOS_NATIVE" >&2
    exit 1
fi

mkdir -p "$BUILD_DIR" "$OUT_LIB_DIR"

if [ ! -d "$CLOUDFLARED_REPO/.git" ]; then
    rm -rf "$CLOUDFLARED_REPO"
    mkdir -p "$(dirname "$CLOUDFLARED_REPO")"
    git clone https://github.com/cloudflare/cloudflared.git "$CLOUDFLARED_REPO"
fi
git -C "$CLOUDFLARED_REPO" fetch --depth 1 origin "$CLOUDFLARED_COMMIT" >/dev/null 2>&1 || true
git -C "$CLOUDFLARED_REPO" checkout --detach "$CLOUDFLARED_COMMIT" >/dev/null 2>&1 || true

GOTOOLCHAIN=go1.27.5 go version >/dev/null
GO_REAL_GOROOT="$(GOTOOLCHAIN=go1.27.5 go env GOROOT)"
PATCHED_GOROOT="$BUILD_DIR/goroot"
rm -rf "$PATCHED_GOROOT"
cp -al "$GO_REAL_GOROOT" "$PATCHED_GOROOT"
chmod u+w "$PATCHED_GOROOT/src/runtime"
rm -f "$PATCHED_GOROOT/src/runtime/tls_arm64.s"
cat > "$PATCHED_GOROOT/src/runtime/tls_arm64.s" <<'EOF'
#include "textflag.h"
#include "go_tls.h"
#include "funcdata.h"
#include "go_asm.h"

TEXT runtime·load_g(SB),NOSPLIT|NOFRAME,$0
	MOVB	runtime·iscgo(SB), R0
	CBZ	R0, nocgo
	MOVD	R30, R27
	BL	ohos_go_get_g(SB)
	MOVD	R27, R30
	MOVD	R0, g
nocgo:
	RET

TEXT runtime·save_g(SB),NOSPLIT|NOFRAME,$0
	MOVB	runtime·iscgo(SB), R0
	CBZ	R0, nocgo
	MOVD	R30, R27
	MOVD	g, R0
	BL	ohos_go_set_g(SB)
	MOVD	R27, R30
nocgo:
	RET
EOF
chmod u+w "$PATCHED_GOROOT/src/runtime/tls_arm64.s"

CC_WRAPPER="$BUILD_DIR/cc_ohos.sh"
cat > "$CC_WRAPPER" <<EOF
#!/bin/sh
exec "$OHOS_NATIVE/llvm/bin/clang" --target=aarch64-linux-ohos --sysroot="$OHOS_NATIVE/sysroot" "\$@"
EOF
chmod +x "$CC_WRAPPER"

export GOROOT="$PATCHED_GOROOT"
export PATH="$PATCHED_GOROOT/bin:$PATH"
export GOFLAGS="-mod=mod"
(
    cd "$TUNNELS_DIR"
    GOTOOLCHAIN=local CGO_ENABLED=1 GOOS=linux GOARCH=arm64 \
        CC="$CC_WRAPPER" AR="$OHOS_NATIVE/llvm/bin/llvm-ar" \
        go build -buildmode=c-archive -o "$BUILD_DIR/libtunnels.a" .
)
rm -f "$TUNNELS_DIR/libtunnels.a" "$TUNNELS_DIR/libtunnels.h"

"$OHOS_NATIVE/llvm/bin/clang" \
    --target=aarch64-linux-ohos \
    --sysroot="$OHOS_NATIVE/sysroot" \
    -fPIC -shared \
    -I"$OHOS_NATIVE/sysroot/usr/include" \
    -I"$BUILD_DIR" \
    "$WRAPPER" "$BUILD_DIR/libtunnels.a" \
    -L"$OHOS_NATIVE/sysroot/usr/lib/aarch64-linux-ohos" \
    -lace_napi.z -lc -lm \
    -o "$BUILD_DIR/libtunnels.so"
"$OHOS_NATIVE/llvm/bin/llvm-strip" --strip-unneeded "$BUILD_DIR/libtunnels.so"
cp "$BUILD_DIR/libtunnels.so" "$OUT_LIB"
ls -lh "$OUT_LIB"
