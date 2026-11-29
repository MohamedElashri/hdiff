#include "HDiffGtkSnapshot.h"
#include <gio/gio.h>
#include <fcntl.h>
#include <unistd.h>

static void email_response(GDBusConnection *bus, const char *sender, const char *path,
                           const char *interface, const char *signal, GVariant *parameters, void *data) {
    guint32 response;
    g_variant_get_child(parameters, 0, "u", &response);
    *(int *)data = response == 0 ? 1 : response == 1 ? 0 : -1;
}

static gboolean email_timeout(void *data) {
    // The portal accepted the request and may still be opening the composer.
    *(int *)data = 1;
    return G_SOURCE_REMOVE;
}

int hdiff_email_report(const char *path) {
    g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus || !(g_dbus_connection_get_capabilities(bus) & G_DBUS_CAPABILITY_FLAGS_UNIX_FD_PASSING)) return -1;

    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return -1;
    g_autoptr(GUnixFDList) files = g_unix_fd_list_new();
    int attachment = g_unix_fd_list_append(files, fd, NULL);
    close(fd);
    if (attachment < 0) return -1;

    const char *portal = "org.freedesktop.portal.Desktop";
    g_autofree char *sender = g_strdup(g_dbus_connection_get_unique_name(bus) + 1);
    g_strdelimit(sender, ".", '_');
    g_autofree char *token = g_uuid_string_random();
    g_strdelimit(token, "-", '_');
    g_autofree char *handle = g_strdup_printf("/org/freedesktop/portal/desktop/request/%s/hdiff_%s", sender, token);
    g_autofree char *token_option = g_strconcat("hdiff_", token, NULL);

    g_autoptr(GMainContext) context = g_main_context_new();
    g_main_context_push_thread_default(context);
    int result = -2;
    guint subscription = g_dbus_connection_signal_subscribe(bus, portal, "org.freedesktop.portal.Request",
        "Response", handle, NULL, G_DBUS_SIGNAL_FLAGS_NONE, email_response, &result, NULL);

    GVariantBuilder options, attachments;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_init(&attachments, G_VARIANT_TYPE("ah"));
    g_variant_builder_add(&attachments, "h", attachment);
    g_variant_builder_add(&options, "{sv}", "attachment_fds", g_variant_builder_end(&attachments));
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token_option));
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) reply = g_dbus_connection_call_with_unix_fd_list_sync(bus, portal,
        "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Email", "ComposeEmail",
        g_variant_new("(sa{sv})", "", &options), G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE,
        8000, files, NULL, NULL, &error);

    if (reply) {
        const char *returned;
        g_variant_get(reply, "(&o)", &returned);
        if (g_str_equal(handle, returned)) {
            g_autoptr(GSource) timeout = g_timeout_source_new_seconds(15);
            g_source_set_callback(timeout, email_timeout, &result, NULL);
            g_source_attach(timeout, context);
            while (result == -2) g_main_context_iteration(context, TRUE);
            g_source_destroy(timeout);
        } else {
            // Older portals may return an unrelated handle. The method call was accepted.
            result = 1;
        }
    } else {
        // A timeout leaves the desktop action's outcome unknown. Avoid opening a second draft.
        result = g_error_matches(error, G_IO_ERROR, G_IO_ERROR_TIMED_OUT) ? 1 : -1;
    }
    g_dbus_connection_signal_unsubscribe(bus, subscription);
    g_main_context_pop_thread_default(context);
    return result;
}
