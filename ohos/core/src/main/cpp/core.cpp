#include "napi/native_api.h"
#include "concord.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <memory>
#include <mutex>
#include <unistd.h>
#include <vector>

namespace {

std::once_flag g_start_once;
std::atomic<int32_t> g_start_result{-1};

int32_t EnsureCoreStarted() {
    std::call_once(g_start_once, []() {
        g_start_result.store(concord_start(nullptr, nullptr));
    });
    return g_start_result.load();
}

napi_value CreateBool(napi_env env, bool value) {
    napi_value result = nullptr;
    napi_get_boolean(env, value, &result);
    return result;
}

napi_value CreateInt32(napi_env env, int32_t value) {
    napi_value result = nullptr;
    napi_create_int32(env, value, &result);
    return result;
}

napi_value CreateInt64(napi_env env, int64_t value) {
    napi_value result = nullptr;
    napi_create_int64(env, value, &result);
    return result;
}

napi_value CreateUndefined(napi_env env) {
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    return result;
}

struct FrameSessionContext {
    napi_threadsafe_function tsfn = nullptr;
    std::atomic<bool> active{true};
};

struct FramePayload {
    std::vector<uint8_t> bytes;
};

void SessionTsfnFinalize(napi_env env, void* finalize_data, void* finalize_hint) {
    auto* holder = reinterpret_cast<std::shared_ptr<FrameSessionContext>*>(finalize_data);
    delete holder;
}

void FrameJsCallback(napi_env env, napi_value js_cb, void* context, void* data) {
    std::unique_ptr<FramePayload> payload(reinterpret_cast<FramePayload*>(data));
    if (env == nullptr || js_cb == nullptr || payload == nullptr) {
        return;
    }

    napi_value array_buffer = nullptr;
    void* raw_data = nullptr;
    if (napi_create_arraybuffer(env, payload->bytes.size(), &raw_data, &array_buffer) != napi_ok) {
        return;
    }
    if (!payload->bytes.empty() && raw_data != nullptr) {
        std::memcpy(raw_data, payload->bytes.data(), payload->bytes.size());
    }

    napi_value uint8_array = nullptr;
    if (napi_create_typedarray(
            env, napi_uint8_array, payload->bytes.size(), array_buffer, 0, &uint8_array) != napi_ok) {
        return;
    }

    napi_value undefined = CreateUndefined(env);
    napi_call_function(env, undefined, js_cb, 1, &uint8_array, nullptr);
}

bool DeliverFrame(void* context, const uint8_t* data, size_t len) {
    auto* holder = reinterpret_cast<std::shared_ptr<FrameSessionContext>*>(context);
    if (holder == nullptr || !(*holder) || !(*holder)->active.load()) {
        return false;
    }

    auto* payload = new FramePayload();
    if (len > 0 && data != nullptr) {
        payload->bytes.assign(data, data + len);
    }

    napi_status status = napi_call_threadsafe_function(
        (*holder)->tsfn, payload, napi_tsfn_nonblocking);
    if (status != napi_ok) {
        delete payload;
        return false;
    }
    return true;
}

void ReleaseSession(void* context) {
    auto* holder = reinterpret_cast<std::shared_ptr<FrameSessionContext>*>(context);
    if (holder == nullptr) {
        return;
    }
    if (*holder) {
        (*holder)->active.store(false);
        if ((*holder)->tsfn != nullptr) {
            napi_release_threadsafe_function((*holder)->tsfn, napi_tsfn_release);
        }
    }
    delete holder;
}

struct ProtectCall {
    int32_t fd;
    std::mutex mutex;
    std::condition_variable cv;
    bool done = false;
    bool ok = false;

    explicit ProtectCall(int32_t socket_fd) : fd(socket_fd) {}

    void Complete(bool result) {
        {
            std::lock_guard<std::mutex> lock(mutex);
            ok = result;
            done = true;
        }
        cv.notify_one();
    }
};

struct HostContext {
    napi_threadsafe_function protect_tsfn = nullptr;
    std::atomic<bool> active{true};
};

void HostTsfnFinalize(napi_env env, void* finalize_data, void* finalize_hint) {
    auto* holder = reinterpret_cast<std::shared_ptr<HostContext>*>(finalize_data);
    delete holder;
}

void FinalizeProtectHolder(napi_env env, void* finalize_data, void* finalize_hint) {
    auto* holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(finalize_data);
    delete holder;
}

napi_value OnProtectResolve(napi_env env, napi_callback_info info) {
    void* data = nullptr;
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, &data);
    auto* holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
    if (holder != nullptr && *holder) {
        bool ok = true;
        if (argc >= 1 && argv[0] != nullptr) {
            napi_valuetype type = napi_undefined;
            napi_typeof(env, argv[0], &type);
            if (type == napi_boolean) {
                napi_get_value_bool(env, argv[0], &ok);
            }
        }
        (*holder)->Complete(ok);
    }
    return nullptr;
}

napi_value OnProtectReject(napi_env env, napi_callback_info info) {
    void* data = nullptr;
    napi_get_cb_info(env, info, nullptr, nullptr, nullptr, &data);
    auto* holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
    if (holder != nullptr && *holder) {
        (*holder)->Complete(false);
    }
    return nullptr;
}

void ProtectJsCallback(napi_env env, napi_value js_cb, void* context, void* data) {
    std::unique_ptr<std::shared_ptr<ProtectCall>> holder(
        reinterpret_cast<std::shared_ptr<ProtectCall>*>(data));
    if (holder == nullptr || !(*holder)) {
        return;
    }
    auto call = *holder;
    if (env == nullptr || js_cb == nullptr) {
        call->Complete(false);
        return;
    }

    napi_value fd_val = CreateInt32(env, call->fd);
    napi_value result = nullptr;
    napi_value undefined = CreateUndefined(env);
    if (napi_call_function(env, undefined, js_cb, 1, &fd_val, &result) != napi_ok ||
        result == nullptr) {
        call->Complete(false);
        return;
    }

    bool is_promise = false;
    napi_is_promise(env, result, &is_promise);
    if (!is_promise) {
        bool ok = true;
        napi_valuetype type = napi_undefined;
        napi_typeof(env, result, &type);
        if (type == napi_boolean) {
            napi_get_value_bool(env, result, &ok);
        }
        call->Complete(ok);
        return;
    }

    napi_value then_fn = nullptr;
    if (napi_get_named_property(env, result, "then", &then_fn) != napi_ok ||
        then_fn == nullptr) {
        call->Complete(false);
        return;
    }

    auto* resolve_holder = new std::shared_ptr<ProtectCall>(call);
    auto* reject_holder = new std::shared_ptr<ProtectCall>(call);
    napi_value resolve_cb = nullptr;
    napi_value reject_cb = nullptr;
    if (napi_create_function(
            env, "onProtectResolve", NAPI_AUTO_LENGTH, OnProtectResolve, resolve_holder, &resolve_cb) != napi_ok ||
        napi_add_finalizer(
            env, resolve_cb, resolve_holder, FinalizeProtectHolder, nullptr, nullptr) != napi_ok) {
        delete resolve_holder;
        delete reject_holder;
        call->Complete(false);
        return;
    }
    if (napi_create_function(
            env, "onProtectReject", NAPI_AUTO_LENGTH, OnProtectReject, reject_holder, &reject_cb) != napi_ok ||
        napi_add_finalizer(
            env, reject_cb, reject_holder, FinalizeProtectHolder, nullptr, nullptr) != napi_ok) {
        delete reject_holder;
        call->Complete(false);
        return;
    }

    napi_value then_args[2] = {resolve_cb, reject_cb};
    if (napi_call_function(env, result, then_fn, 2, then_args, nullptr) != napi_ok) {
        call->Complete(false);
    }
}

bool HostProtect(void* context, int32_t fd) {
    auto* holder = reinterpret_cast<std::shared_ptr<HostContext>*>(context);
    if (holder == nullptr || !(*holder) || !(*holder)->active.load()) {
        return false;
    }

    auto call = std::make_shared<ProtectCall>(fd);
    auto* call_holder = new std::shared_ptr<ProtectCall>(call);
    if (napi_call_threadsafe_function(
            (*holder)->protect_tsfn, call_holder, napi_tsfn_nonblocking) != napi_ok) {
        delete call_holder;
        return false;
    }

    std::unique_lock<std::mutex> lock(call->mutex);
    call->cv.wait_for(lock, std::chrono::seconds(5), [&call]() { return call->done; });
    return call->done && call->ok;
}

int32_t HostResolveUid(
    void* context, int32_t protocol, const char* source, const char* target) {
    return -1;
}

size_t HostResolvePackage(
    void* context, int32_t uid, uint8_t* buffer, size_t capacity) {
    return 0;
}

void ReleaseHost(void* context) {
    auto* holder = reinterpret_cast<std::shared_ptr<HostContext>*>(context);
    if (holder == nullptr) {
        return;
    }
    if (*holder) {
        (*holder)->active.store(false);
        if ((*holder)->protect_tsfn != nullptr) {
            napi_release_threadsafe_function((*holder)->protect_tsfn, napi_tsfn_release);
        }
    }
    delete holder;
}

napi_value StartCore(napi_env env, napi_callback_info info) {
    return CreateInt32(env, EnsureCoreStarted());
}

napi_value OpenSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1) {
        return CreateInt64(env, 0);
    }

    if (EnsureCoreStarted() != 0) {
        return CreateInt64(env, 0);
    }

    auto ctx = std::make_shared<FrameSessionContext>();
    auto* tsfn_holder = new std::shared_ptr<FrameSessionContext>(ctx);
    napi_value resource_name = nullptr;
    napi_create_string_utf8(env, "concordFrame", NAPI_AUTO_LENGTH, &resource_name);

    if (napi_create_threadsafe_function(
            env,
            argv[0],
            nullptr,
            resource_name,
            0,
            1,
            tsfn_holder,
            SessionTsfnFinalize,
            nullptr,
            FrameJsCallback,
            &ctx->tsfn) != napi_ok) {
        delete tsfn_holder;
        return CreateInt64(env, 0);
    }

    auto* callback_holder = new std::shared_ptr<FrameSessionContext>(ctx);
    uint64_t session = concord_open_callback(DeliverFrame, callback_holder, ReleaseSession);
    return CreateInt64(env, static_cast<int64_t>(session));
}

napi_value SendFrame(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 2) {
        return CreateBool(env, false);
    }

    int64_t session = 0;
    if (napi_get_value_int64(env, argv[0], &session) != napi_ok || session <= 0) {
        return CreateBool(env, false);
    }

    bool is_typed_array = false;
    napi_is_typedarray(env, argv[1], &is_typed_array);
    if (is_typed_array) {
        napi_typedarray_type type;
        size_t length = 0;
        void* data = nullptr;
        napi_value arraybuffer = nullptr;
        size_t byte_offset = 0;
        if (napi_get_typedarray_info(
                env, argv[1], &type, &length, &data, &arraybuffer, &byte_offset) != napi_ok) {
            return CreateBool(env, false);
        }
        int32_t sent = concord_send(
            static_cast<uint64_t>(session), reinterpret_cast<const uint8_t*>(data), length);
        return CreateBool(env, sent != 0);
    }

    bool is_array_buffer = false;
    napi_is_arraybuffer(env, argv[1], &is_array_buffer);
    if (is_array_buffer) {
        void* data = nullptr;
        size_t length = 0;
        if (napi_get_arraybuffer_info(env, argv[1], &data, &length) != napi_ok) {
            return CreateBool(env, false);
        }
        int32_t sent = concord_send(
            static_cast<uint64_t>(session), reinterpret_cast<const uint8_t*>(data), length);
        return CreateBool(env, sent != 0);
    }

    return CreateBool(env, false);
}

napi_value CloseSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc >= 1) {
        int64_t session = 0;
        if (napi_get_value_int64(env, argv[0], &session) == napi_ok && session > 0) {
            concord_close(static_cast<uint64_t>(session));
        }
    }
    return CreateUndefined(env);
}

napi_value SetPlatformHost(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);

    if (argc < 1 || argv[0] == nullptr) {
        return CreateInt32(env, concord_set_platform_host(nullptr));
    }

    napi_valuetype type = napi_undefined;
    napi_typeof(env, argv[0], &type);
    if (type == napi_null || type == napi_undefined) {
        return CreateInt32(env, concord_set_platform_host(nullptr));
    }

    auto ctx = std::make_shared<HostContext>();
    auto* tsfn_holder = new std::shared_ptr<HostContext>(ctx);
    napi_value resource_name = nullptr;
    napi_create_string_utf8(env, "concordProtect", NAPI_AUTO_LENGTH, &resource_name);

    if (napi_create_threadsafe_function(
            env,
            argv[0],
            nullptr,
            resource_name,
            0,
            1,
            tsfn_holder,
            HostTsfnFinalize,
            nullptr,
            ProtectJsCallback,
            &ctx->protect_tsfn) != napi_ok) {
        delete tsfn_holder;
        return CreateInt32(env, -1);
    }

    auto* host_holder = new std::shared_ptr<HostContext>(ctx);
    ConcordPlatformHost host{};
    host.context = host_holder;
    host.protect = HostProtect;
    host.resolve_uid = HostResolveUid;
    host.resolve_package = HostResolvePackage;
    host.release = ReleaseHost;
    return CreateInt32(env, concord_set_platform_host(&host));
}

napi_value AdoptFd(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1) {
        return CreateInt64(env, 0);
    }

    int32_t fd = -1;
    if (napi_get_value_int32(env, argv[0], &fd) != napi_ok || fd < 0) {
        return CreateInt64(env, 0);
    }

    if (EnsureCoreStarted() != 0) {
        return CreateInt64(env, 0);
    }

    int32_t duplicated = dup(fd);
    if (duplicated < 0) {
        return CreateInt64(env, 0);
    }
    return CreateInt64(env, static_cast<int64_t>(concord_adopt_fd(duplicated)));
}

}  // namespace

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[] = {
        { "startCore", nullptr, StartCore, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "openSession", nullptr, OpenSession, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sendFrame", nullptr, SendFrame, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "closeSession", nullptr, CloseSession, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "setPlatformHost", nullptr, SetPlatformHost, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "adoptFd", nullptr, AdoptFd, nullptr, nullptr, nullptr, napi_default, nullptr },
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);
    return exports;
}
EXTERN_C_END

static napi_module coreModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "core",
    .nm_priv = ((void*)0),
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterCoreModule(void) {
    napi_module_register(&coreModule);
}
