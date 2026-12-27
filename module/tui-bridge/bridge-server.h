#ifndef TUI_BRIDGE_SERVER_H
#define TUI_BRIDGE_SERVER_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int bridge_cli_main(int argc, char **argv);

// Initialize once, then serialize requests and disconnects on the bridge thread.
// Each connection has a unique ID for its lifetime.
void bridge_server_init(void);
void bridge_client_request(uint64_t client_id, const char *json_line);
void bridge_client_disconnect(uint64_t client_id);

// Implemented by the transport. Enqueue a copy without reentering the bridge.
// Called from the bridge or IME watcher thread. The line has no trailing LF.
void bridge_server_send(uint64_t client_id, const char *json_line);

#ifdef __cplusplus
}
#endif

#endif
