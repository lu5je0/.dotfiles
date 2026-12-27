#pragma once
#include <sys/un.h>

namespace tui {
bool socket_address(sockaddr_un& addr);
int local_listener();
int ensure_server(char* executable);
}  // namespace tui
