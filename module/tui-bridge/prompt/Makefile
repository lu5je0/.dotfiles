CFLAGS += -O2 -DNDEBUG -DTUI_BRIDGE_SHARED -DTUI_BRIDGE_VERSION='"$(shell cat VERSION)"'
ifeq ($(TUI_BRIDGE_MANAGED),1)
CPPFLAGS += -DTUI_BRIDGE_MANAGED
endif
CXXFLAGS += -std=c++17 -funsigned-char -O2 -DNDEBUG -Wall -pthread
LDLIBS += -lgit2 -lz
ifeq ($(TARGET),mac)
LDLIBS += -liconv -framework Carbon -framework AppKit -framework CoreFoundation -framework Security
else
CFLAGS += -Ilinux/gen $(shell pkg-config --cflags dbus-1 wayland-client x11)
LDLIBS += $(shell pkg-config --libs dbus-1 wayland-client x11)
endif
CPP := linux/local.cc linux/server.cc linux/stats.cc $(wildcard prompt/src/*.cc)
OBJS := $(patsubst %.m,build/%.o,$(SOURCES:%.c=build/%.o)) $(CPP:%.cc=build/%.o)

.PHONY: shared check
shared: $(OBJS)
	$(CXX) $(LDFLAGS) -pthread -o "$(OUT)" $^ $(LDLIBS)

build/%.o: %.cc prompt/Makefile
	@mkdir -p $(@D)
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) -MMD -MP -c $< -o $@

build/%.o: %.m prompt/Makefile VERSION
	@mkdir -p $(@D)
	$(CC) $(CPPFLAGS) $(CFLAGS) -fobjc-arc -fblocks -MMD -MP -c $< -o $@

build/%.o: %.c prompt/Makefile VERSION
	@mkdir -p $(@D)
	$(CC) $(CPPFLAGS) $(CFLAGS) -MMD -MP -c $< -o $@

check: build/prompt/src/highlight.o
	$(CXX) $(CPPFLAGS) $(CXXFLAGS) -iquote prompt/src $(LDFLAGS) prompt/test-highlight.cpp $< -o build/test-highlight
	./build/test-highlight

-include $(OBJS:.o=.d)
