#include "napi/native_api.h"
#include "libtunnels.h"
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <fcntl.h>
#include <unistd.h>

static __thread void* ohos_go_g __attribute__((tls_model("global-dynamic")));

void* ohos_go_get_g(void) { return ohos_go_g; }
void ohos_go_set_g(void* g) { ohos_go_g = g; }

static char* copy_arg(napi_env env, napi_value value) {
    size_t len = 0;
    if (napi_get_value_string_utf8(env, value, NULL, 0, &len) != napi_ok) {
        char* empty = (char*)malloc(1);
        if (empty != NULL) empty[0] = '\0';
        return empty;
    }
    char* buf = (char*)malloc(len + 1);
    if (buf == NULL) return NULL;
    size_t copied = 0;
    napi_get_value_string_utf8(env, value, buf, len + 1, &copied);
    buf[copied] = '\0';
    return buf;
}

static napi_value arg_or_empty(napi_env env, size_t argc, napi_value* argv, size_t idx) {
    if (idx < argc) return argv[idx];
    napi_value undef;
    napi_get_undefined(env, &undef);
    return undef;
}

static napi_value RedirectLog(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {0};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    char* path = copy_arg(env, arg_or_empty(env, argc, argv, 0));
    if (path != NULL && path[0] != '\0') {
        int fd = open(path, O_WRONLY | O_CREAT | O_APPEND, 0644);
        if (fd >= 0) {
            dup2(fd, 1);
            dup2(fd, 2);
            close(fd);
        }
    }
    free(path);
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

static napi_value StartTunnel(napi_env env, napi_callback_info info) {
    size_t argc = 5;
    napi_value argv[5] = {0};
    napi_get_cb_info(env, info, &argc, argv, NULL, NULL);
    char* provider = copy_arg(env, arg_or_empty(env, argc, argv, 0));
    char* localUrl = copy_arg(env, arg_or_empty(env, argc, argv, 1));
    char* arg1 = copy_arg(env, arg_or_empty(env, argc, argv, 2));
    char* arg2 = copy_arg(env, arg_or_empty(env, argc, argv, 3));
    char* logFile = copy_arg(env, arg_or_empty(env, argc, argv, 4));
    if (provider != NULL && localUrl != NULL && arg1 != NULL && arg2 != NULL && logFile != NULL) {
        NativeStartTunnel(provider, localUrl, arg1, arg2, logFile);
    }
    free(provider);
    free(localUrl);
    free(arg1);
    free(arg2);
    free(logFile);
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

static napi_value StopTunnel(napi_env env, napi_callback_info info) {
    (void)info;
    NativeStopTunnel();
    napi_value result;
    napi_get_undefined(env, &result);
    return result;
}

static napi_value GetStatus(napi_env env, napi_callback_info info) {
    (void)info;
    char* json = NativeGetStatus();
    napi_value result;
    if (json == NULL) {
        napi_create_string_utf8(env, "{\"state\":\"error\",\"endpoints\":[],\"message\":\"no status\"}", NAPI_AUTO_LENGTH, &result);
        return result;
    }
    napi_create_string_utf8(env, json, NAPI_AUTO_LENGTH, &result);
    FreeCString(json);
    return result;
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        {"redirectLog", NULL, RedirectLog, NULL, NULL, NULL, napi_default, NULL},
        {"startTunnel", NULL, StartTunnel, NULL, NULL, NULL, napi_default, NULL},
        {"stopTunnel", NULL, StopTunnel, NULL, NULL, NULL, napi_default, NULL},
        {"getStatus", NULL, GetStatus, NULL, NULL, NULL, napi_default, NULL},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module tunnelsModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = NULL,
    .nm_register_func = Init,
    .nm_modname = "tunnels",
    .nm_priv = NULL,
    .reserved = {0},
};

__attribute__((constructor)) void RegisterTunnelsModule(void) {
    napi_module_register(&tunnelsModule);
}
