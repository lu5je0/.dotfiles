#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef _WIN32
#include <windows.h>
#else
#include <sys/time.h>
#endif

#ifdef TUI_BRIDGE_SHARED
#include <pthread.h>
#include "bridge-server.h"
#endif

#include "bridge-status.h"
#include "im.h"
#include "platform.h"
#include "request-dispatch.h"
#include "third_party/cjson/cJSON.h"

#ifndef TUI_BRIDGE_VERSION
#error "Build with build.sh to set TUI_BRIDGE_VERSION"
#endif

#ifdef _WIN32
static double get_time_ms(void) {
  static LARGE_INTEGER freq = {0};
  if (freq.QuadPart == 0) {
    QueryPerformanceFrequency(&freq);
  }
  LARGE_INTEGER counter;
  QueryPerformanceCounter(&counter);
  return (double)counter.QuadPart * 1000.0 / (double)freq.QuadPart;
}
#else
static double get_time_ms(void) {
  struct timeval tv;
  gettimeofday(&tv, NULL);
  return (double)tv.tv_sec * 1000.0 + (double)tv.tv_usec / 1000.0;
}
#endif

#ifdef TUI_BRIDGE_SHARED
static bool server_mode;
static bridge_client_t *clients;
// Only the bridge thread changes the list. The IME thread reads it for events.
static pthread_mutex_t clients_lock = PTHREAD_MUTEX_INITIALIZER;

static int set_watch_locked(bridge_client_t *client, bool enable) {
  if (client->watching == enable) {
    return BRIDGE_STATUS_OK;
  }
  // Leave the shared watcher and its baseline alone while others use it.
  for (const bridge_client_t *it = clients; it; it = it->next) {
    if (it != client && it->watching) {
      client->watching = enable;
      return BRIDGE_STATUS_OK;
    }
  }
#ifdef __APPLE__
  im_watch(enable);
  int status = BRIDGE_STATUS_OK;
#else
  int status = bridge_ime_watch(enable);
#endif
  if (status == BRIDGE_STATUS_OK) {
    client->watching = enable;
  }
  return status;
}

int bridge_client_watch(bridge_client_t *client, bool enable) {
  pthread_mutex_lock(&clients_lock);
  int status = set_watch_locked(client, enable);
  pthread_mutex_unlock(&clients_lock);
  return status;
}

static bridge_client_t **find_client(uint64_t id) {
  bridge_client_t **link = &clients;
  while (*link && (*link)->id != id) {
    link = &(*link)->next;
  }
  return link;
}

void bridge_client_disconnect(uint64_t client_id) {
  pthread_mutex_lock(&clients_lock);
  bridge_client_t **link = find_client(client_id);
  bridge_client_t *client = *link;
  if (client) {
    set_watch_locked(client, false);
    *link = client->next;
#ifdef __APPLE__
    free(client->saved_source);
#endif
    free(client);
  }
  pthread_mutex_unlock(&clients_lock);
}

void bridge_server_init(void) {
  server_mode = true;
  bridge_platform_init();
#ifndef __APPLE__
  atexit(bridge_ime_shutdown);
#endif
}

static void send_server_message(const bridge_client_t *client, const char *line) {
  if (client) {
    bridge_server_send(client->id, line);
    return;
  }
  pthread_mutex_lock(&clients_lock);
  for (const bridge_client_t *it = clients; it; it = it->next) {
    if (it->watching) {
      bridge_server_send(it->id, line);
    }
  }
  pthread_mutex_unlock(&clients_lock);
}
#endif

static void output_begin(void) {
#ifdef _WIN32
  _lock_file(stdout);
#endif
}

static void output_end(void) {
  fflush(stdout);
#ifdef _WIN32
  _unlock_file(stdout);
#endif
}

static void print_json_message(const bridge_client_t *client, cJSON *json) {
  char *out = cJSON_PrintUnformatted(json);
  if (!out) {
    return;
  }
#ifdef TUI_BRIDGE_SHARED
  if (server_mode) {
    send_server_message(client, out);
    cJSON_free(out);
    return;
  }
#else
  (void)client;
#endif
  output_begin();
  fputs(out, stdout);
  fputc('\n', stdout);
  output_end();
  cJSON_free(out);
}

static void add_rt_field(cJSON *json, double rt_ms) {
  char rt_text[32];
  snprintf(rt_text, sizeof(rt_text), "%.3f", rt_ms);
  cJSON_AddStringToObject(json, "rt", rt_text);
}

void bridge_emit_ime_changed_full(const char *source_id, const char *state) {
  cJSON *json = cJSON_CreateObject();
  if (!json) {
    return;
  }
  cJSON_AddStringToObject(json, "event", "ime_changed");
  cJSON_AddStringToObject(json, "source_id", source_id ? source_id : "");
  if (state) {
    cJSON_AddStringToObject(json, "state", state);
  }
  print_json_message(NULL, json);
  cJSON_Delete(json);
}

void bridge_emit_ime_changed(const char *source_id) {
  bridge_emit_ime_changed_full(source_id, NULL);
}

void bridge_emit_ime_changed_state(const char *state) {
  bridge_emit_ime_changed_full(state, state);
}

static void respond_error(const bridge_client_t *client, int id,
                          const char *code, const char *message) {
  cJSON *json = cJSON_CreateObject();
  cJSON *error = cJSON_CreateObject();
  if (!json || !error) {
    cJSON_Delete(json);
    cJSON_Delete(error);
    return;
  }
  cJSON_AddNumberToObject(json, "id", id);
  cJSON_AddBoolToObject(json, "ok", 0);
  cJSON_AddStringToObject(error, "code", code);
  cJSON_AddStringToObject(error, "message", message);
  cJSON_AddItemToObject(json, "error", error);
  print_json_message(client, json);
  cJSON_Delete(json);
}

static void respond_state(const bridge_client_t *client, int id,
                          const char *state, double rt_ms) {
  cJSON *json = cJSON_CreateObject();
  cJSON *result = cJSON_CreateObject();
  if (!json || !result) {
    cJSON_Delete(json);
    cJSON_Delete(result);
    return;
  }
  cJSON_AddNumberToObject(json, "id", id);
  cJSON_AddBoolToObject(json, "ok", 1);
  cJSON_AddStringToObject(result, "state", state ? state : "");
  cJSON_AddItemToObject(json, "result", result);
  add_rt_field(json, rt_ms);
  print_json_message(client, json);
  cJSON_Delete(json);
}

static void respond_text(const bridge_client_t *client, int id,
                         const char *text, double rt_ms) {
  cJSON *json = cJSON_CreateObject();
  cJSON *result = cJSON_CreateObject();
  if (!json || !result) {
    cJSON_Delete(json);
    cJSON_Delete(result);
    return;
  }
  cJSON_AddNumberToObject(json, "id", id);
  cJSON_AddBoolToObject(json, "ok", 1);
  cJSON_AddStringToObject(result, "text", text ? text : "");
  cJSON_AddItemToObject(json, "result", result);
  add_rt_field(json, rt_ms);
  print_json_message(client, json);
  cJSON_Delete(json);
}

static void respond_empty(const bridge_client_t *client, int id, double rt_ms) {
  cJSON *json = cJSON_CreateObject();
  cJSON *result = cJSON_CreateObject();
  if (!json || !result) {
    cJSON_Delete(json);
    cJSON_Delete(result);
    return;
  }
  cJSON_AddNumberToObject(json, "id", id);
  cJSON_AddBoolToObject(json, "ok", 1);
  cJSON_AddItemToObject(json, "result", result);
  add_rt_field(json, rt_ms);
  print_json_message(client, json);
  cJSON_Delete(json);
}

static void respond_image(const bridge_client_t *client, int id,
                          const char *data, double rt_ms) {
  cJSON *json = cJSON_CreateObject();
  cJSON *result = cJSON_CreateObject();
  if (!json || !result) {
    cJSON_Delete(json);
    cJSON_Delete(result);
    return;
  }
  cJSON_AddNumberToObject(json, "id", id);
  cJSON_AddBoolToObject(json, "ok", 1);
  cJSON_AddStringToObject(result, "mime", "image/png");
  cJSON_AddStringToObject(result, "data", data ? data : "");
  cJSON_AddItemToObject(json, "result", result);
  add_rt_field(json, rt_ms);
  print_json_message(client, json);
  cJSON_Delete(json);
}

typedef struct {
  int id;
  int has_id;
  const char *module;
  const char *method;
  cJSON *root;
  cJSON *params;
  int has_params;
} request_fields_t;

static int parse_request_fields(const char *line, request_fields_t *req) {
  memset(req, 0, sizeof(*req));
  req->root = cJSON_ParseWithOpts(line, NULL, 1);
  if (!req->root || !cJSON_IsObject(req->root)) {
    cJSON_Delete(req->root);
    req->root = NULL;
    return -1;
  }

  cJSON *id = cJSON_GetObjectItemCaseSensitive(req->root, "id");
  if (cJSON_IsNumber(id)) {
    double value = id->valuedouble;
    int int_value = id->valueint;
    if ((double)int_value == value) {
      req->id = int_value;
      req->has_id = 1;
    }
  }

  cJSON *module = cJSON_GetObjectItemCaseSensitive(req->root, "module");
  if (cJSON_IsString(module) && module->valuestring) {
    req->module = module->valuestring;
  }

  cJSON *method = cJSON_GetObjectItemCaseSensitive(req->root, "method");
  if (cJSON_IsString(method) && method->valuestring) {
    req->method = method->valuestring;
  }

  req->params = cJSON_GetObjectItemCaseSensitive(req->root, "params");
  if (req->params) {
    req->has_params = 1;
  }

  return 0;
}

static void free_request_fields(request_fields_t *req) {
  if (req->root) {
    cJSON_Delete(req->root);
    req->root = NULL;
  }
}

static void process_request(bridge_client_t *client, const char *line) {
  request_fields_t req;

  if (parse_request_fields(line, &req) != 0 || !req.has_id) {
    respond_error(client, 0, "INVALID_REQUEST", "missing id");
    free_request_fields(&req);
    return;
  }
  if (!req.module || !req.method) {
    respond_error(client, req.id, "INVALID_REQUEST", "missing module/method");
    free_request_fields(&req);
    return;
  }
  if (req.has_params && !cJSON_IsObject(req.params)) {
    respond_error(client, req.id, "INVALID_REQUEST", "params must be an object");
    free_request_fields(&req);
    return;
  }

  double start_time = get_time_ms();
  bridge_dispatch_result_t result;

  bridge_dispatch_request(client, req.module, req.method,
                          req.has_params ? req.params : NULL, &result);

  if (result.kind == BRIDGE_DISPATCH_STATE) {
    respond_state(client, req.id, result.state, get_time_ms() - start_time);
  } else if (result.kind == BRIDGE_DISPATCH_TEXT) {
    respond_text(client, req.id, result.text, get_time_ms() - start_time);
  } else if (result.kind == BRIDGE_DISPATCH_IMAGE) {
    respond_image(client, req.id, result.text, get_time_ms() - start_time);
  } else if (result.kind == BRIDGE_DISPATCH_EMPTY) {
    respond_empty(client, req.id, get_time_ms() - start_time);
  } else {
    respond_error(client, req.id, result.error_code, result.message);
  }

  bridge_dispatch_result_free(&result);
  free_request_fields(&req);
}

static void process_json_line(const char *line) {
  process_request(NULL, line);
}

#ifdef TUI_BRIDGE_SHARED
void bridge_client_request(uint64_t client_id, const char *json_line) {
  pthread_mutex_lock(&clients_lock);
  bridge_client_t **link = find_client(client_id);
  bridge_client_t *client = *link;
  if (!client) {
    client = calloc(1, sizeof(*client));
    if (client) {
      client->id = client_id;
      *link = client;
    }
  }
  pthread_mutex_unlock(&clients_lock);
  if (!client) {
    bridge_client_t peer = {.id = client_id};
    respond_error(&peer, 0, "INTERNAL_ERROR", "out of memory");
    return;
  }

  process_request(client, json_line);
}
#endif

static void print_usage(const char *prog_name) {
  fprintf(stderr,
          "Usage: %s [-i|--interactive] [-j|--json <request>] [-h|--help] [--version]\n",
          prog_name);
#ifdef TUI_BRIDGE_SHARED
  fprintf(stderr, "       %s stats [--json]\n", prog_name);
#endif
}

static int run_interactive_mode(void) {
  size_t cap = 8192;
  char *line = (char *)malloc(cap);
  if (!line) {
    return 1;
  }

  while (true) {
    size_t len = 0;
    int c;
    while ((c = getc(stdin)) != EOF && c != '\n') {
      if (len + 1 >= cap) {
        size_t new_cap = cap * 2;
        char *grown = (char *)realloc(line, new_cap);
        if (!grown) {
          free(line);
          return 1;
        }
        line = grown;
        cap = new_cap;
      }
      line[len++] = (char)c;
    }

    if (c == EOF && len == 0) {
      break;
    }

    line[len] = '\0';
    if (len > 0 && line[len - 1] == '\r') {
      line[--len] = '\0';
    }

    if (len == 0) {
      if (c == EOF) {
        break;
      }
      continue;
    }
    if (strcmp(line, "exit") == 0) {
      break;
    }
    process_json_line(line);

    if (c == EOF) {
      break;
    }
  }

  free(line);
  return 0;
}

#ifdef TUI_BRIDGE_SHARED
int bridge_cli_main(int argc, char *argv[]) {
#else
int main(int argc, char *argv[]) {
#endif
  if (argc == 2 && strcmp(argv[1], "--version") == 0) {
    puts(TUI_BRIDGE_VERSION);
    return 0;
  }

  bool interactive_mode = false;
  bool show_help = false;
  const char *json_request = NULL;

  for (int i = 1; i < argc; i++) {
    if (strcmp(argv[i], "-h") == 0 || strcmp(argv[i], "--help") == 0) {
      show_help = true;
      break;
    }
    if (strcmp(argv[i], "-i") == 0 || strcmp(argv[i], "--interactive") == 0) {
      interactive_mode = true;
      continue;
    }
    if ((strcmp(argv[i], "-j") == 0 || strcmp(argv[i], "--json") == 0) &&
        i + 1 < argc) {
      json_request = argv[i + 1];
      i++;
      continue;
    }
    fprintf(stderr, "Unknown or incomplete argument: %s\n", argv[i]);
    print_usage(argv[0]);
    return 1;
  }

  if (show_help) {
    print_usage(argv[0]);
    return 0;
  }

  bridge_platform_init();
#ifndef __APPLE__
  atexit(bridge_ime_shutdown);
#endif

  if (json_request) {
    process_json_line(json_request);
    return 0;
  }

  if (interactive_mode) {
#ifdef __APPLE__
    im_run_interactive(process_json_line);
    return 0;
#else
    return run_interactive_mode();
#endif
  }

  print_usage(argv[0]);
  return 1;
}
