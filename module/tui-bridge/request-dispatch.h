#ifndef TUI_BRIDGE_REQUEST_DISPATCH_H
#define TUI_BRIDGE_REQUEST_DISPATCH_H

#include <stdbool.h>
#include <stdint.h>

#include "third_party/cjson/cJSON.h"

// A NULL client uses the platform's process-local CLI state.
typedef struct bridge_client {
  uint64_t id;
#ifdef __APPLE__
  char *saved_source;
#else
  bool restore_ime;
#endif
  bool watching;
  struct bridge_client *next;
} bridge_client_t;

#ifdef TUI_BRIDGE_SHARED
int bridge_client_watch(bridge_client_t *client, bool enable);
#endif

typedef enum {
  BRIDGE_DISPATCH_EMPTY = 0,
  BRIDGE_DISPATCH_STATE = 1,
  BRIDGE_DISPATCH_TEXT = 2,
  BRIDGE_DISPATCH_ERROR = 3,
  BRIDGE_DISPATCH_IMAGE = 4,
} bridge_dispatch_kind_t;

typedef struct {
  bridge_dispatch_kind_t kind;
  const char *error_code;
  char message[128];
  char state[16];
  char *text;
} bridge_dispatch_result_t;

void bridge_dispatch_result_init(bridge_dispatch_result_t *result);
void bridge_dispatch_result_free(bridge_dispatch_result_t *result);

void bridge_dispatch_request(bridge_client_t *client, const char *module,
                             const char *method, cJSON *params,
                             bridge_dispatch_result_t *result);

#endif
