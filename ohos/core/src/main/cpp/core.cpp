#include "napi/native_api.h"
#include "bride.h"
#include "libclash.h"
#include <chrono>
#include <cstring>
#include <cstdlib>
#include <future>
#include <memory>
#include <mutex>
#include <string>
#include <unistd.h>

enum class InterfaceType {
    Invoke,
    Tun,
};

struct TunInterface {
    InterfaceType type = InterfaceType::Tun;
    napi_threadsafe_function protect;
    napi_threadsafe_function resolveUid;
};

struct InvokeInterface {
    InterfaceType type = InterfaceType::Invoke;
    napi_threadsafe_function onResult;
};

struct ResolveUidCall {
    int protocol;
    std::string source;
    std::string target;
    std::mutex mu;
    bool settled = false;
    std::promise<int> promise;

    ResolveUidCall(int p, const char *s, const char *t)
        : protocol(p), source(s != nullptr ? s : ""), target(t != nullptr ? t : "") {}

    void settle(int value) {
        std::lock_guard<std::mutex> lock(mu);
        if (!settled) {
            settled = true;
            promise.set_value(value);
        }
    }
};

struct ProtectCall {
    int fd;
    std::mutex mu;
    bool settled = false;
    std::promise<int> promise;

    explicit ProtectCall(int f) : fd(f) {}

    void settle(int value) {
        std::lock_guard<std::mutex> lock(mu);
        if (!settled) {
            settled = true;
            promise.set_value(value);
        }
    }
};

struct StartTunWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
    TunInterface *tunInterface = nullptr;
    int fd = -1;
    char *stack = nullptr;
    char *address = nullptr;
    char *dns = nullptr;
    char *options = nullptr;
    bool started = false;
};

struct StopTunWork {
    napi_async_work work = nullptr;
    napi_deferred deferred = nullptr;
};

static void ClearPendingException(napi_env env) {
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
        napi_value ignored = nullptr;
        napi_get_and_clear_last_exception(env, &ignored);
    }
}

static char *GetValueStringUtf8(napi_env env, napi_value value) {
    size_t length = 0;
    napi_get_value_string_utf8(env, value, nullptr, 0, &length);
    char *result = static_cast<char*>(malloc(length + 1));
    napi_get_value_string_utf8(env, value, result, length + 1, &length);
    return result;
}

static int GetValueInt32(napi_env env, napi_value value) {
    int result = 0;
    napi_get_value_int32(env, value, &result);
    return result;
}

static bool GetValueBool(napi_env env, napi_value value) {
    bool result = false;
    napi_get_value_bool(env, value, &result);
    return result;
}

static napi_value CreateValueStringUtf8(napi_env env, const char *data) {
    napi_value result = nullptr;
    napi_create_string_utf8(env, data != nullptr ? data : "", NAPI_AUTO_LENGTH, &result);
    return result;
}

static napi_value CreateValueInt32(napi_env env, int data) {
    napi_value result = nullptr;
    napi_create_int32(env, data, &result);
    return result;
}

void InvokeMethodCallJsCallback(napi_env env, napi_value callback, void *context, void *data) {
    if (env == nullptr || callback == nullptr) {
        free(data);
        return;
    }
    napi_value global = nullptr;
    if (napi_get_global(env, &global) == napi_ok) {
        napi_value argv = CreateValueStringUtf8(env, reinterpret_cast<char*>(data));
        napi_value result = nullptr;
        napi_call_function(env, global, callback, 1, &argv, &result);
        ClearPendingException(env);
    }
    free(data);
}

static napi_value ProtectCallbackResolve(napi_env env, napi_callback_info info) {
    void *data = nullptr;
    napi_get_cb_info(env, info, nullptr, nullptr, nullptr, &data);
    if (data != nullptr) {
        auto *holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
        (*holder)->settle(1);
        delete holder;
    }
    return nullptr;
}

static napi_value ProtectCallbackReject(napi_env env, napi_callback_info info) {
    void *data = nullptr;
    napi_get_cb_info(env, info, nullptr, nullptr, nullptr, &data);
    if (data != nullptr) {
        auto *holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
        (*holder)->settle(0);
        delete holder;
    }
    return nullptr;
}

void ProtectCallJsCallback(napi_env env, napi_value callback, void *context, void *data) {
    auto *holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
    std::shared_ptr<ProtectCall> call = *holder;
    delete holder;
    if (env == nullptr || callback == nullptr) {
        call->settle(0);
        return;
    }
    napi_value global = nullptr;
    if (napi_get_global(env, &global) != napi_ok) {
        ClearPendingException(env);
        call->settle(0);
        return;
    }
    napi_value argv = CreateValueInt32(env, call->fd);
    napi_value result = nullptr;
    if (napi_call_function(env, global, callback, 1, &argv, &result) != napi_ok || result == nullptr) {
        ClearPendingException(env);
        call->settle(0);
        return;
    }
    bool isPromise = false;
    if (napi_is_promise(env, result, &isPromise) != napi_ok || !isPromise) {
        ClearPendingException(env);
        call->settle(0);
        return;
    }
    napi_value then = nullptr;
    if (napi_get_named_property(env, result, "then", &then) != napi_ok || then == nullptr) {
        ClearPendingException(env);
        call->settle(0);
        return;
    }
    auto *thenHolder = new std::shared_ptr<ProtectCall>(call);
    napi_value resolve = nullptr;
    napi_value reject = nullptr;
    if (napi_create_function(env, "onProtectResolve", NAPI_AUTO_LENGTH, ProtectCallbackResolve, thenHolder, &resolve) != napi_ok ||
        napi_create_function(env, "onProtectReject", NAPI_AUTO_LENGTH, ProtectCallbackReject, thenHolder, &reject) != napi_ok) {
        ClearPendingException(env);
        call->settle(0);
        delete thenHolder;
        return;
    }
    napi_value thenArgs[2] = {resolve, reject};
    if (napi_call_function(env, result, then, 2, thenArgs, nullptr) != napi_ok) {
        ClearPendingException(env);
        call->settle(0);
        delete thenHolder;
    }
}

void ResolveUidCallJsCallback(napi_env env, napi_value callback, void *context, void *data) {
    auto *holder = reinterpret_cast<std::shared_ptr<ResolveUidCall>*>(data);
    std::shared_ptr<ResolveUidCall> call = *holder;
    delete holder;
    if (env == nullptr || callback == nullptr) {
        call->settle(-1);
        return;
    }
    napi_value global = nullptr;
    if (napi_get_global(env, &global) != napi_ok) {
        ClearPendingException(env);
        call->settle(-1);
        return;
    }
    napi_value argv[3] = {
        CreateValueInt32(env, call->protocol),
        CreateValueStringUtf8(env, call->source.c_str()),
        CreateValueStringUtf8(env, call->target.c_str()),
    };
    napi_value result = nullptr;
    if (napi_call_function(env, global, callback, 3, argv, &result) != napi_ok || result == nullptr) {
        ClearPendingException(env);
        call->settle(-1);
        return;
    }
    call->settle(GetValueInt32(env, result));
}

static napi_value InvokeMethod(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    InvokeInterface *invokeInterface = new InvokeInterface();
    napi_create_threadsafe_function(env, argv[0], nullptr, CreateValueStringUtf8(env, "onResult"), 0, 1, nullptr, nullptr, nullptr, InvokeMethodCallJsCallback, &invokeInterface->onResult);
    invokeMethod(invokeInterface, GetValueStringUtf8(env, argv[1]));
    return nullptr;
}

static void ExecuteStartTun(napi_env env, void *data) {
    StartTunWork *work = reinterpret_cast<StartTunWork*>(data);
    work->started = startTUN(work->tunInterface, dup(work->fd), work->stack, work->address, work->dns, work->options);
}

static void CompleteStartTun(napi_env env, napi_status status, void *data) {
    StartTunWork *work = reinterpret_cast<StartTunWork*>(data);
    napi_value result = nullptr;
    napi_get_boolean(env, status == napi_ok && work->started, &result);
    napi_resolve_deferred(env, work->deferred, result);
    napi_delete_async_work(env, work->work);
    delete work;
}

static napi_value StartTUN(napi_env env, napi_callback_info info) {
    size_t argc = 7;
    napi_value argv[7] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    StartTunWork *work = new StartTunWork();
    napi_value promise = nullptr;
    napi_create_promise(env, &work->deferred, &promise);
    work->fd = GetValueInt32(env, argv[2]);
    work->stack = GetValueStringUtf8(env, argv[3]);
    work->address = GetValueStringUtf8(env, argv[4]);
    work->dns = GetValueStringUtf8(env, argv[5]);
    if (argc >= 7 && argv[6] != nullptr) {
        work->options = GetValueStringUtf8(env, argv[6]);
    } else {
        work->options = strdup("{}");
    }
    work->tunInterface = new TunInterface();
    napi_create_threadsafe_function(env, argv[0], nullptr, CreateValueStringUtf8(env, "protect"), 0, 1, nullptr, nullptr, nullptr, ProtectCallJsCallback, &work->tunInterface->protect);
    napi_create_threadsafe_function(env, argv[1], nullptr, CreateValueStringUtf8(env, "resolveUid"), 0, 1, nullptr, nullptr, nullptr, ResolveUidCallJsCallback, &work->tunInterface->resolveUid);
    napi_create_async_work(env, nullptr, CreateValueStringUtf8(env, "startTUN"), ExecuteStartTun, CompleteStartTun, work, &work->work);
    napi_queue_async_work(env, work->work);
    return promise;
}

static napi_value QuickSetup(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value argv[3] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    InvokeInterface *invokeInterface = new InvokeInterface();
    napi_create_threadsafe_function(env, argv[0], nullptr, CreateValueStringUtf8(env, "onResult"), 0, 1, nullptr, nullptr, nullptr, InvokeMethodCallJsCallback, &invokeInterface->onResult);
    quickSetup(invokeInterface, GetValueStringUtf8(env, argv[1]), GetValueStringUtf8(env, argv[2]));
    return nullptr;
}

static napi_value SetEventListener(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    napi_valuetype type = napi_undefined;
    if (argc > 0) {
        napi_typeof(env, argv[0], &type);
    }
    if (argc == 0 || type == napi_undefined || type == napi_null) {
        setEventListener(nullptr);
        return nullptr;
    }
    InvokeInterface *invokeInterface = new InvokeInterface();
    napi_create_threadsafe_function(env, argv[0], nullptr, CreateValueStringUtf8(env, "onResult"), 0, 1, nullptr, nullptr, nullptr, InvokeMethodCallJsCallback, &invokeInterface->onResult);
    setEventListener(invokeInterface);
    return nullptr;
}

static napi_value GetTotalTraffic(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    char *data = getTotalTraffic(GetValueBool(env, argv[0]));
    napi_value result = CreateValueStringUtf8(env, data);
    free(data);
    return result;
}

static napi_value GetTraffic(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    char *data = getTraffic(GetValueBool(env, argv[0]));
    napi_value result = CreateValueStringUtf8(env, data);
    free(data);
    return result;
}

static void ExecuteStopTun(napi_env env, void *data) {
    stopTun();
}

static void CompleteStopTun(napi_env env, napi_status status, void *data) {
    StopTunWork *work = reinterpret_cast<StopTunWork*>(data);
    napi_value result = nullptr;
    napi_get_undefined(env, &result);
    napi_resolve_deferred(env, work->deferred, result);
    napi_delete_async_work(env, work->work);
    delete work;
}

static napi_value StopTun(napi_env env, napi_callback_info info) {
    StopTunWork *work = new StopTunWork();
    napi_value promise = nullptr;
    napi_create_promise(env, &work->deferred, &promise);
    napi_create_async_work(env, nullptr, CreateValueStringUtf8(env, "stopTun"), ExecuteStopTun, CompleteStopTun, work, &work->work);
    napi_queue_async_work(env, work->work);
    return promise;
}

static napi_value StartListener(napi_env env, napi_callback_info info) {
    startListener();
    return nullptr;
}

static napi_value StopListener(napi_env env, napi_callback_info info) {
    stopListener();
    return nullptr;
}

static napi_value ForceGC(napi_env env, napi_callback_info info) {
    forceGC();
    return nullptr;
}

static napi_value UpdateDns(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    updateDns(GetValueStringUtf8(env, argv[0]));
    return nullptr;
}

static napi_value ResetNetwork(napi_env env, napi_callback_info info) {
    resetNetwork();
    return nullptr;
}

static int call_tun_interface_protect_impl(void *tun_interface, const int fd) {
    if (tun_interface == nullptr) {
        return 0;
    }
    TunInterface *tunInterface = reinterpret_cast<TunInterface*>(tun_interface);
    auto call = std::make_shared<ProtectCall>(fd);
    std::future<int> future = call->promise.get_future();
    auto *holder = new std::shared_ptr<ProtectCall>(call);
    if (napi_call_threadsafe_function(tunInterface->protect, holder, napi_tsfn_nonblocking) != napi_ok) {
        delete holder;
        return 0;
    }
    if (future.wait_for(std::chrono::seconds(3)) != std::future_status::ready) {
        return 0;
    }
    return future.get();
}

static int call_tun_interface_resolve_uid_impl(void *tun_interface, const int protocol, const char *source, const char *target) {
    if (tun_interface == nullptr) {
        return -1;
    }
    TunInterface *tunInterface = reinterpret_cast<TunInterface*>(tun_interface);
    auto call = std::make_shared<ResolveUidCall>(protocol, source, target);
    std::future<int> future = call->promise.get_future();
    auto *holder = new std::shared_ptr<ResolveUidCall>(call);
    if (napi_call_threadsafe_function(tunInterface->resolveUid, holder, napi_tsfn_nonblocking) != napi_ok) {
        delete holder;
        return -1;
    }
    if (future.wait_for(std::chrono::seconds(1)) != std::future_status::ready) {
        return -1;
    }
    return future.get();
}

static void call_invoke_interface_result_impl(void *invoke_interface, const char *data) {
    if (invoke_interface == nullptr) {
        return;
    }
    InvokeInterface *invokeInterface = reinterpret_cast<InvokeInterface*>(invoke_interface);
    char *dataCopy = nullptr;
    if (data != nullptr) {
        size_t length = std::strlen(data);
        dataCopy = static_cast<char*>(malloc(length + 1));
        std::memcpy(dataCopy, data, length + 1);
    }
    if (napi_call_threadsafe_function(invokeInterface->onResult, dataCopy, napi_tsfn_nonblocking) != napi_ok) {
        free(dataCopy);
    }
}

static void release_object_impl(void *obj) {
    if (obj == nullptr) {
        return;
    }
    if (*reinterpret_cast<InterfaceType*>(obj) == InterfaceType::Tun) {
        TunInterface *tunInterface = reinterpret_cast<TunInterface*>(obj);
        napi_release_threadsafe_function(tunInterface->protect, napi_tsfn_release);
        napi_release_threadsafe_function(tunInterface->resolveUid, napi_tsfn_release);
        delete tunInterface;
        return;
    }
    InvokeInterface *invokeInterface = reinterpret_cast<InvokeInterface*>(obj);
    napi_release_threadsafe_function(invokeInterface->onResult, napi_tsfn_release);
    delete invokeInterface;
}

static void free_string_impl(char *data) {
    free(data);
}

EXTERN_C_START
static napi_value Init(napi_env env, napi_value exports)
{
    napi_property_descriptor desc[] = {
        { "invokeMethod", nullptr, InvokeMethod, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "startTUN", nullptr, StartTUN, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "quickSetup", nullptr, QuickSetup, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "setEventListener", nullptr, SetEventListener, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "getTotalTraffic", nullptr, GetTotalTraffic, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "getTraffic", nullptr, GetTraffic, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "stopTun", nullptr, StopTun, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "startListener", nullptr, StartListener, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "stopListener", nullptr, StopListener, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "forceGC", nullptr, ForceGC, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "updateDns", nullptr, UpdateDns, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "resetNetwork", nullptr, ResetNetwork, nullptr, nullptr, nullptr, napi_default, nullptr }
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);

    protect_func = &call_tun_interface_protect_impl;
    resolve_uid_func = &call_tun_interface_resolve_uid_impl;
    result_func = &call_invoke_interface_result_impl;
    release_object_func = &release_object_impl;
    free_string_func = &free_string_impl;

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

extern "C" __attribute__((constructor)) void RegisterCoreModule(void)
{
    napi_module_register(&coreModule);
}
