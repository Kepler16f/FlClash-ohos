#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*ConcordCallback)(void* context);
typedef bool (*ConcordDeliver)(void* context, const uint8_t* data, size_t len);

typedef struct ConcordPlatformHost {
  void* context;
  bool (*protect)(void* context, int32_t fd);
  int32_t (*resolve_uid)(
      void* context, int32_t protocol, const char* source, const char* target);
  size_t (*resolve_package)(
      void* context, int32_t uid, uint8_t* buffer, size_t capacity);
  ConcordCallback release;
} ConcordPlatformHost;

int32_t concord_start(ConcordCallback on_thread_start, void* context);
int32_t concord_set_platform_host(const ConcordPlatformHost* host);
uint64_t concord_open_callback(
    ConcordDeliver deliver, void* context, ConcordCallback release);
int32_t concord_send(uint64_t session, const uint8_t* data, size_t len);
void concord_close(uint64_t session);
uint64_t concord_adopt_fd(int32_t fd);

#ifdef __cplusplus
}
#endif
