#include "napi/native_api.h"
#include "concord.h"

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <fcntl.h>
#include <memory>
#include <mutex>
#include <signal.h>
#include <string>
#include <ucontext.h>
#include <unistd.h>
#include <vector>

namespace {

std::once_flag g_start_once;
std::atomic<int32_t> g_start_result{-1};
std::atomic<int64_t> g_deliver_ok{0};
std::atomic<int64_t> g_deliver_fail{0};
std::atomic<int32_t> g_last_tsfn_status{0};
std::atomic<int> g_diag_fd{-1};
std::atomic<int> g_trace_count{0};

void DiagWriteRaw(const char* buf, size_t len) {
    int fd = g_diag_fd.load(std::memory_order_relaxed);
    if (fd >= 0 && buf != nullptr && len > 0) {
        ssize_t ignored = write(fd, buf, len);
        (void)ignored;
    }
}

void DiagTrace(const std::string& line) {
    if (g_trace_count.fetch_add(1, std::memory_order_relaxed) < 120) {
        std::string msg = line + "\n";
        DiagWriteRaw(msg.c_str(), msg.size());
    }
}

size_t AppendStr(char* dst, size_t pos, size_t cap, const char* s) {
    while (*s != '\0' && pos < cap) {
        dst[pos++] = *s++;
    }
    return pos;
}

size_t AppendInt(char* dst, size_t pos, size_t cap, int64_t v) {
    char tmp[32];
    size_t n = 0;
    uint64_t u = 0;
    if (v < 0) {
        if (pos < cap) dst[pos++] = '-';
        u = static_cast<uint64_t>(-(v + 1)) + 1;
    } else {
        u = static_cast<uint64_t>(v);
    }
    do {
        tmp[n++] = static_cast<char>('0' + (u % 10));
        u /= 10;
    } while (u > 0 && n < sizeof(tmp));
    while (n > 0 && pos < cap) {
        dst[pos++] = tmp[--n];
    }
    return pos;
}

size_t AppendHex(char* dst, size_t pos, size_t cap, uintptr_t v) {
    static const char kHex[] = "0123456789abcdef";
    pos = AppendStr(dst, pos, cap, "0x");
    char tmp[20];
    size_t n = 0;
    do {
        tmp[n++] = kHex[v & 0xf];
        v >>= 4;
    } while (v > 0 && n < sizeof(tmp));
    while (n > 0 && pos < cap) {
        dst[pos++] = tmp[--n];
    }
    return pos;
}

void CrashSignalHandler(int sig, siginfo_t* info, void* ucontext) {
    char buf[256];
    size_t pos = 0;
    pos = AppendStr(buf, pos, sizeof(buf), "[CRASH sig=");
    pos = AppendInt(buf, pos, sizeof(buf), sig);
    if (info != nullptr) {
        pos = AppendStr(buf, pos, sizeof(buf), " code=");
        pos = AppendInt(buf, pos, sizeof(buf), info->si_code);
        pos = AppendStr(buf, pos, sizeof(buf), " addr=");
        pos = AppendHex(buf, pos, sizeof(buf), reinterpret_cast<uintptr_t>(info->si_addr));
    }
#if defined(__aarch64__)
    if (ucontext != nullptr) {
        auto* uc = reinterpret_cast<const ucontext_t*>(ucontext);
        pos = AppendStr(buf, pos, sizeof(buf), " x8=");
        pos = AppendInt(buf, pos, sizeof(buf), static_cast<int64_t>(uc->uc_mcontext.regs[8]));
        pos = AppendStr(buf, pos, sizeof(buf), " pc=");
        pos = AppendHex(buf, pos, sizeof(buf), static_cast<uintptr_t>(uc->uc_mcontext.pc));
        pos = AppendStr(buf, pos, sizeof(buf), " lr=");
        pos = AppendHex(buf, pos, sizeof(buf), static_cast<uintptr_t>(uc->uc_mcontext.regs[30]));
    }
#else
    (void)ucontext;
#endif
    int comm_fd = open("/proc/thread-self/comm", O_RDONLY);
    if (comm_fd >= 0) {
        char comm[32];
        ssize_t n = read(comm_fd, comm, sizeof(comm) - 1);
        close(comm_fd);
        if (n > 0) {
            while (n > 0 && (comm[n - 1] == '\n' || comm[n - 1] == '\r')) {
                --n;
            }
            comm[n] = '\0';
            pos = AppendStr(buf, pos, sizeof(buf), " thr=");
            pos = AppendStr(buf, pos, sizeof(buf), comm);
        }
    }
    pos = AppendStr(buf, pos, sizeof(buf), "]\n");
    DiagWriteRaw(buf, pos);
    raise(sig);
}

void InstallCrashHandlers() {
    static std::once_flag once;
    std::call_once(once, []() {
        const int sigs[] = {SIGSEGV, SIGABRT, SIGBUS, SIGILL, SIGSYS, SIGFPE};
        for (int sig : sigs) {
            struct sigaction sa {};
            sa.sa_sigaction = CrashSignalHandler;
            sigemptyset(&sa.sa_mask);
            sa.sa_flags = SA_SIGINFO | SA_RESETHAND;
            sigaction(sig, &sa, nullptr);
        }
    });
}

void ClearPendingException(napi_env env) {
    bool pending = false;
    if (napi_is_exception_pending(env, &pending) == napi_ok && pending) {
        napi_value ignored = nullptr;
        napi_get_and_clear_last_exception(env, &ignored);
    }
}

napi_value CreateStringUtf8(napi_env env, const std::string& value) {
    napi_value result = nullptr;
    napi_create_string_utf8(env, value.c_str(), value.size(), &result);
    return result;
}

int32_t EnsureCoreStarted() {
    std::call_once(g_start_once, []() {
        DiagTrace("[startCore:enter]");
        int32_t rc = concord_start(nullptr, nullptr);
        g_start_result.store(rc);
        DiagTrace("[startCore:exit=" + std::to_string(rc) + "]");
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

    napi_handle_scope scope = nullptr;
    if (napi_open_handle_scope(env, &scope) != napi_ok) {
        scope = nullptr;
    }

    DiagTrace("[js_cb:in len=" + std::to_string(payload->bytes.size()) + "]");

    napi_value array_buffer = nullptr;
    void* raw_data = nullptr;
    if (napi_create_arraybuffer(env, payload->bytes.size(), &raw_data, &array_buffer) != napi_ok) {
        if (scope != nullptr) napi_close_handle_scope(env, scope);
        return;
    }
    if (!payload->bytes.empty() && raw_data != nullptr) {
        std::memcpy(raw_data, payload->bytes.data(), payload->bytes.size());
    }

    napi_value uint8_array = nullptr;
    if (napi_create_typedarray(
            env, napi_uint8_array, payload->bytes.size(), array_buffer, 0, &uint8_array) != napi_ok) {
        if (scope != nullptr) napi_close_handle_scope(env, scope);
        return;
    }

    napi_value global = nullptr;
    if (napi_get_global(env, &global) != napi_ok || global == nullptr) {
        ClearPendingException(env);
        if (scope != nullptr) napi_close_handle_scope(env, scope);
        return;
    }
    napi_value call_result = nullptr;
    napi_call_function(env, global, js_cb, 1, &uint8_array, &call_result);
    ClearPendingException(env);
    DiagTrace("[js_cb:out]");
    if (scope != nullptr) {
        napi_close_handle_scope(env, scope);
    }
}

bool DeliverFrame(void* context, const uint8_t* data, size_t len) {
    auto* holder = reinterpret_cast<std::shared_ptr<FrameSessionContext>*>(context);
    if (holder == nullptr || !(*holder) || !(*holder)->active.load()) {
        g_deliver_fail.fetch_add(1);
        g_last_tsfn_status.store(-100);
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
        g_deliver_fail.fetch_add(1);
        g_last_tsfn_status.store(static_cast<int32_t>(status));
        DiagTrace("[deliver:fail st=" + std::to_string(status) + "]");
        return false;
    }
    g_deliver_ok.fetch_add(1);
    DiagTrace("[deliver:ok len=" + std::to_string(len) + "]");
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
            if (done) {
                return;
            }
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

napi_value OnProtectResolve(napi_env env, napi_callback_info info) {
    void* data = nullptr;
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, &data);
    auto* holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
    if (holder != nullptr) {
        if (*holder) {
            bool ok = true;
            if (argc >= 1 && argv[0] != nullptr) {
                napi_valuetype type = napi_undefined;
                if (napi_typeof(env, argv[0], &type) == napi_ok && type == napi_boolean) {
                    napi_get_value_bool(env, argv[0], &ok);
                }
            }
            (*holder)->Complete(ok);
        }
        delete holder;
    }
    return nullptr;
}

napi_value OnProtectReject(napi_env env, napi_callback_info info) {
    void* data = nullptr;
    napi_get_cb_info(env, info, nullptr, nullptr, nullptr, &data);
    auto* holder = reinterpret_cast<std::shared_ptr<ProtectCall>*>(data);
    if (holder != nullptr) {
        if (*holder) {
            (*holder)->Complete(false);
        }
        delete holder;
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

    napi_handle_scope scope = nullptr;
    if (napi_open_handle_scope(env, &scope) != napi_ok) {
        scope = nullptr;
    }
    auto close_scope = [&]() {
        if (scope != nullptr) {
            napi_close_handle_scope(env, scope);
            scope = nullptr;
        }
    };

    napi_value fd_val = CreateInt32(env, call->fd);
    napi_value result = nullptr;
    napi_value global = nullptr;
    if (napi_get_global(env, &global) != napi_ok || global == nullptr ||
        napi_call_function(env, global, js_cb, 1, &fd_val, &result) != napi_ok ||
        result == nullptr) {
        ClearPendingException(env);
        call->Complete(false);
        close_scope();
        return;
    }

    napi_valuetype result_type = napi_undefined;
    napi_typeof(env, result, &result_type);
    if (result_type == napi_boolean) {
        bool ok = false;
        napi_get_value_bool(env, result, &ok);
        call->Complete(ok);
        close_scope();
        return;
    }

    napi_value then_fn = nullptr;
    napi_valuetype then_type = napi_undefined;
    if (napi_get_named_property(env, result, "then", &then_fn) != napi_ok ||
        then_fn == nullptr ||
        napi_typeof(env, then_fn, &then_type) != napi_ok ||
        then_type != napi_function) {
        ClearPendingException(env);
        call->Complete(false);
        close_scope();
        return;
    }

    auto* then_holder = new std::shared_ptr<ProtectCall>(call);
    napi_value resolve_cb = nullptr;
    napi_value reject_cb = nullptr;
    if (napi_create_function(
            env, "onProtectResolve", NAPI_AUTO_LENGTH, OnProtectResolve, then_holder, &resolve_cb) != napi_ok ||
        napi_create_function(
            env, "onProtectReject", NAPI_AUTO_LENGTH, OnProtectReject, then_holder, &reject_cb) != napi_ok) {
        ClearPendingException(env);
        delete then_holder;
        call->Complete(false);
        close_scope();
        return;
    }

    napi_value then_args[2] = {resolve_cb, reject_cb};
    napi_value then_result = nullptr;
    if (napi_call_function(env, result, then_fn, 2, then_args, &then_result) != napi_ok) {
        ClearPendingException(env);
        delete then_holder;
        call->Complete(false);
    }
    close_scope();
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

napi_value InitDiagnostics(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (argc < 1) {
        return CreateBool(env, false);
    }
    size_t len = 0;
    if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &len) != napi_ok || len == 0) {
        ClearPendingException(env);
        return CreateBool(env, false);
    }
    std::string path(len, '\0');
    napi_get_value_string_utf8(env, argv[0], &path[0], len + 1, &len);
    int fd = open(path.c_str(), O_CREAT | O_WRONLY | O_TRUNC | O_APPEND, 0644);
    if (fd < 0) {
        return CreateBool(env, false);
    }
    int prev = g_diag_fd.exchange(fd);
    if (prev >= 0 && prev != fd) {
        close(prev);
    }
    dup2(fd, STDERR_FILENO);
    g_trace_count.store(0);
    InstallCrashHandlers();
    DiagTrace("[diag:ready]");
    return CreateBool(env, true);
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
    DiagTrace("[openSession=" + std::to_string(session) + "]");
    return CreateInt64(env, static_cast<int64_t>(session));
}

std::string SendFrameImpl(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2] = {nullptr, nullptr};
    napi_status cb_status = napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr);
    if (cb_status != napi_ok || argc < 2) {
        return "ERR:napi_argc=" + std::to_string(argc) + ",st=" + std::to_string(cb_status);
    }

    int64_t session = 0;
    napi_valuetype session_type = napi_undefined;
    napi_typeof(env, argv[0], &session_type);
    napi_status session_status = napi_get_value_int64(env, argv[0], &session);
    if (session_status != napi_ok) {
        ClearPendingException(env);
        if (session_type == napi_bigint) {
            bool lossless = false;
            session_status = napi_get_value_bigint_int64(env, argv[0], &session, &lossless);
        }
    }
    if (session_status != napi_ok || session <= 0) {
        return "ERR:napi_session=" + std::to_string(session) +
            ",type=" + std::to_string(session_type) +
            ",st=" + std::to_string(session_status);
    }

    auto dispatch = [session](const uint8_t* ptr, size_t len) -> std::string {
        std::string preview;
        if (ptr != nullptr && len > 0) {
            size_t take = len < 80 ? len : 80;
            preview.assign(reinterpret_cast<const char*>(ptr), take);
        }
        DiagTrace("[send:in s=" + std::to_string(session) + " len=" + std::to_string(len) + " " + preview + "]");
        int32_t sent = concord_send(static_cast<uint64_t>(session), ptr, len);
        DiagTrace("[send:out rc=" + std::to_string(sent) + "]");
        if (sent != 0) {
            return "";
        }
        return "ERR:concord_send=0(session=" + std::to_string(session) +
            ",len=" + std::to_string(len) +
            ",started=" + std::to_string(g_start_result.load()) +
            ",deliver_ok=" + std::to_string(g_deliver_ok.load()) +
            ",deliver_fail=" + std::to_string(g_deliver_fail.load()) +
            ",last_tsfn=" + std::to_string(g_last_tsfn_status.load()) + ")";
    };

    bool is_typed_array = false;
    napi_is_typedarray(env, argv[1], &is_typed_array);
    if (is_typed_array) {
        napi_typedarray_type type = napi_uint8_array;
        size_t length = 0;
        void* data = nullptr;
        napi_value arraybuffer = nullptr;
        size_t byte_offset = 0;
        napi_status ta_status = napi_get_typedarray_info(
            env, argv[1], &type, &length, &data, &arraybuffer, &byte_offset);
        if (ta_status != napi_ok) {
            ClearPendingException(env);
            return "ERR:napi_ta_info_st=" + std::to_string(ta_status);
        }
        const uint8_t* ptr = reinterpret_cast<const uint8_t*>(data);
        if (arraybuffer != nullptr && (ptr == nullptr || byte_offset > 0)) {
            void* ab_data = nullptr;
            size_t ab_length = 0;
            if (napi_get_arraybuffer_info(env, arraybuffer, &ab_data, &ab_length) == napi_ok &&
                ab_data != nullptr && byte_offset + length <= ab_length) {
                if (ptr == nullptr || ptr == ab_data) {
                    ptr = reinterpret_cast<const uint8_t*>(ab_data) + byte_offset;
                }
            }
        }
        if (length > 0 && ptr == nullptr) {
            return "ERR:napi_ta_null(len=" + std::to_string(length) + ")";
        }
        return dispatch(ptr, length);
    }

    bool is_array_buffer = false;
    napi_is_arraybuffer(env, argv[1], &is_array_buffer);
    if (is_array_buffer) {
        void* data = nullptr;
        size_t length = 0;
        napi_status ab_status = napi_get_arraybuffer_info(env, argv[1], &data, &length);
        if (ab_status != napi_ok) {
            ClearPendingException(env);
            return "ERR:napi_ab_info_st=" + std::to_string(ab_status);
        }
        return dispatch(reinterpret_cast<const uint8_t*>(data), length);
    }

    napi_valuetype frame_type = napi_undefined;
    napi_typeof(env, argv[1], &frame_type);
    if (frame_type == napi_string) {
        size_t length = 0;
        napi_get_value_string_utf8(env, argv[1], nullptr, 0, &length);
        std::string text(length, '\0');
        if (length > 0) {
            napi_get_value_string_utf8(env, argv[1], &text[0], length + 1, &length);
        }
        return dispatch(reinterpret_cast<const uint8_t*>(text.data()), length);
    }

    return "ERR:napi_arg1_type=" + std::to_string(frame_type);
}

napi_value SendFrame(napi_env env, napi_callback_info info) {
    return CreateBool(env, SendFrameImpl(env, info).empty());
}

napi_value SendFrameDiag(napi_env env, napi_callback_info info) {
    return CreateStringUtf8(env, SendFrameImpl(env, info));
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
        { "initDiagnostics", nullptr, InitDiagnostics, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "startCore", nullptr, StartCore, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "openSession", nullptr, OpenSession, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sendFrame", nullptr, SendFrame, nullptr, nullptr, nullptr, napi_default, nullptr },
        { "sendFrameDiag", nullptr, SendFrameDiag, nullptr, nullptr, nullptr, napi_default, nullptr },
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
