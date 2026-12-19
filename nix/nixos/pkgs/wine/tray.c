// SPDX-License-Identifier: LGPL-2.1-or-later
#include <gio/gio.h>
#include <string.h>
#include "tray.h"

#define WATCHER "org.kde.StatusNotifierWatcher"
#define ITEM "org.kde.StatusNotifierItem"
#define PATH "/StatusNotifierItem"
#define METHOD(name) "<method name='" name "'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
#define PROP(name, type) "<property name='" name "' type='" type "' access='read'/>"

static const char xml[] =
    "<node><interface name='" ITEM "'>"
    METHOD("Activate") METHOD("SecondaryActivate") METHOD("ContextMenu")
    PROP("Category", "s") PROP("Id", "s") PROP("Title", "s") PROP("Status", "s")
    PROP("IconPixmap", "a(iiay)") PROP("ItemIsMenu", "b") PROP("XWine", "b")
    "<signal name='NewIcon'/><signal name='NewTitle'/>"
    "</interface></node>";

struct item {
    GDBusConnection *bus;
    guint watch, object;
    struct tray_update data;
};

static GMainContext *context;
static GDBusNodeInfo *node;
static GHashTable *items;
static char *address;
static GQueue clicks = G_QUEUE_INIT;

static GVariant *get_property(GDBusConnection *bus, const char *sender, const char *path,
                              const char *iface, const char *name, GError **error, gpointer user)
{
    struct tray_update *data = user;
    if (!strcmp(name, "Category")) return g_variant_new_string("ApplicationStatus");
    if (!strcmp(name, "Id")) return g_variant_new_string(data->app[0] ? data->app : "Wine");
    if (!strcmp(name, "Title")) return g_variant_new_string(data->title[0] ? data->title : data->app);
    if (!strcmp(name, "Status")) return g_variant_new_string("Active");
    if (!strcmp(name, "ItemIsMenu")) return g_variant_new_boolean(FALSE);
    if (!strcmp(name, "XWine")) return g_variant_new_boolean(TRUE);
    if (!strcmp(name, "IconPixmap")) {
        GVariant *pixels = g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, data->pixels, sizeof(data->pixels), 1);
        GVariant *icon = g_variant_new("(ii@ay)", TRAY_SIZE, TRAY_SIZE, pixels);
        return g_variant_new_array(NULL, &icon, 1);
    }
    return NULL;
}

static void activate(GDBusConnection *bus, const char *sender, const char *path,
                     const char *iface, const char *method, GVariant *args,
                     GDBusMethodInvocation *invocation, gpointer user)
{
    struct tray_update *data = user;
    struct tray_click *click = g_new(struct tray_click, 1);
    click->window = data->window;
    click->message = !strcmp(method, "ContextMenu") ? 0x204 :
                     !strcmp(method, "SecondaryActivate") ? 0x207 : 0x201;
    g_variant_get(args, "(ii)", &click->x, &click->y);
    g_queue_push_tail(&clicks, click);
    g_dbus_method_invocation_return_value(invocation, NULL);
}

static const GDBusInterfaceVTable vtable = { .method_call = activate, .get_property = get_property };

static void register_item(GDBusConnection *bus, const char *name, const char *owner, gpointer user)
{
    g_dbus_connection_call(bus, owner, "/StatusNotifierWatcher", WATCHER,
                           "RegisterStatusNotifierItem", g_variant_new("(s)", PATH),
                           NULL, G_DBUS_CALL_FLAGS_NONE, 3000, NULL, NULL, NULL);
}

static void free_item(gpointer ptr)
{
    struct item *item = ptr;
    if (item->watch) g_bus_unwatch_name(item->watch);
    if (item->object) g_dbus_connection_unregister_object(item->bus, item->object);
    if (item->bus) {
        g_dbus_connection_close(item->bus, NULL, NULL, NULL);
        g_object_unref(item->bus);
    }
    g_free(item);
}

static gboolean apply_update(gpointer ptr)
{
    struct tray_update *data = ptr;
    gpointer key = GUINT_TO_POINTER(data->window);
    struct item *item = g_hash_table_lookup(items, key);
    if (!item) {
        // Each icon needs a unique bus owner so removal unregisters just that icon.
        item = g_new0(struct item, 1);
        item->bus = g_dbus_connection_new_for_address_sync(address,
            G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT | G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION,
            NULL, NULL, NULL);
        if (!item->bus) goto failed;
        item->object = g_dbus_connection_register_object(item->bus, PATH, node->interfaces[0],
                                                         &vtable, &item->data, NULL, NULL);
        if (!item->object) goto failed;
        item->watch = g_bus_watch_name_on_connection(item->bus, WATCHER, G_BUS_NAME_WATCHER_FLAGS_NONE,
                                                     register_item, NULL, NULL, NULL);
        g_hash_table_insert(items, key, item);
    }
    gboolean title_changed = strcmp(item->data.title, data->title) != 0;
    item->data = *data;
    // DrawIconEx produces premultiplied BGRA. SNI expects straight ARGB in network order.
    for (size_t i = 0; i < G_N_ELEMENTS(data->pixels); i++) {
        guint32 p = data->pixels[i], a = p >> 24, out = a << 24;
        if (a) {
            for (int shift = 0; shift <= 16; shift += 8) {
                guint32 channel = (p >> shift) & 255;
                out |= MIN(255u, (channel * 255 + a / 2) / a) << shift;
            }
        }
        item->data.pixels[i] = GUINT32_TO_BE(out);
    }
    g_dbus_connection_emit_signal(item->bus, NULL, PATH, ITEM, "NewIcon", NULL, NULL);
    if (title_changed)
        g_dbus_connection_emit_signal(item->bus, NULL, PATH, ITEM, "NewTitle", NULL, NULL);
    return G_SOURCE_REMOVE;
failed:
    g_warning("Wine: cannot export tray item");
    free_item(item);
    return G_SOURCE_REMOVE;
}

static gboolean remove_item(gpointer key)
{
    g_hash_table_remove(items, key);
    return G_SOURCE_REMOVE;
}

static int init(void *arg)
{
    address = g_dbus_address_get_for_bus_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!address) return -1;
    node = g_dbus_node_info_new_for_xml(xml, NULL);
    if (!node) return -1;
    context = g_main_context_new();
    items = g_hash_table_new_full(g_direct_hash, g_direct_equal, NULL, free_item);
    return 0;
}

// Only the explorer event thread dispatches GLib callbacks. Never block the window thread.
static int wait_click(void *arg)
{
    struct tray_click *click;
    g_main_context_push_thread_default(context);
    while (!(click = g_queue_pop_head(&clicks))) g_main_context_iteration(context, TRUE);
    *(struct tray_click *)arg = *click;
    g_free(click);
    g_main_context_pop_thread_default(context);
    return 0;
}

static int update(void *arg)
{
    g_main_context_invoke_full(context, G_PRIORITY_DEFAULT, apply_update,
                               g_memdup2(arg, sizeof(struct tray_update)), g_free);
    return 0;
}

static int remove_icon(void *arg)
{
    g_main_context_invoke(context, remove_item, GUINT_TO_POINTER(*(unsigned int *)arg));
    return 0;
}

int (*const __wine_unix_call_funcs[])(void *) = {
    [TRAY_INIT] = init, [TRAY_WAIT] = wait_click,
    [TRAY_UPDATE] = update, [TRAY_REMOVE] = remove_icon
};
