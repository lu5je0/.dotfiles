#ifndef TUI_BRIDGE_IM_H
#define TUI_BRIDGE_IM_H

#include <stdbool.h>
#include <stddef.h>

void bridge_emit_ime_changed(const char *source_id);
void bridge_emit_ime_changed_state(const char *state);
void bridge_emit_ime_changed_full(const char *source_id, const char *state);

#ifdef __APPLE__
// Returns "ascii"
const char *im_normal(char **saved);
// Returns "ime" or "ascii"
const char *im_insert(const char *saved);
// Enable/disable ime watch (emit events on input source change)
void im_watch(bool enable);
// Run interactive mode with RunLoop support (for notifications)
void im_run_interactive(void (*line_handler)(const char *line));
#else
int bridge_ime_normal(char *state_out, size_t state_out_sz);
// restore: "ime"/"ascii" to force a target; NULL falls back to the process-local
// state saved by the most recent bridge_ime_normal.
int bridge_ime_insert(const char *restore, char *state_out, size_t state_out_sz);
int bridge_ime_watch(bool enable);
unsigned long bridge_ime_watch_error(void);
const char *bridge_ime_watch_error_step(void);
void bridge_ime_shutdown(void);
#endif

#endif
