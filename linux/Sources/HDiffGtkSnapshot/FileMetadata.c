#include "HDiffGtkSnapshot.h"
#include <dlfcn.h>
#include <gtk/gtk.h>

void *hdiff_file_thumbnail(const char *path, int size) {
    GdkPixbuf *pixbuf = gdk_pixbuf_new_from_file_at_scale(path, size, size, TRUE, NULL);
    if (!pixbuf) return NULL;
    gchar *bytes = NULL;
    gsize length = 0;
    gboolean saved = gdk_pixbuf_save_to_buffer(pixbuf, &bytes, &length, "png", NULL, NULL);
    g_object_unref(pixbuf);
    return saved ? g_bytes_new_take(bytes, length) : NULL;
}

char *hdiff_image_profile(const char *path) {
    GdkPixbuf *pixbuf = gdk_pixbuf_new_from_file_at_scale(path, 1, 1, TRUE, NULL);
    if (!pixbuf) return NULL;
    const char *encoded = gdk_pixbuf_get_option(pixbuf, "icc-profile");
    if (!encoded || !*encoded) { g_object_unref(pixbuf); return NULL; }
    char *description = NULL;
    gsize length = 0;
    guchar *bytes = g_base64_decode(encoded, &length);
    g_object_unref(pixbuf);
    void *library = dlopen("liblcms2.so.2", RTLD_LAZY | RTLD_LOCAL);
    if (library && length <= G_MAXUINT32) {
        void *(*open_profile)(const void *, uint32_t) = dlsym(library, "cmsOpenProfileFromMem");
        int (*close_profile)(void *) = dlsym(library, "cmsCloseProfile");
        uint32_t (*info)(void *, int, const char *, const char *, char *, uint32_t) = dlsym(library, "cmsGetProfileInfoASCII");
        if (open_profile && close_profile && info) {
            void *profile = open_profile(bytes, (uint32_t)length);
            if (profile) {
                char name[512] = {0};
                // cmsInfoDescription is the first cmsInfoType value.
                if (info(profile, 0, "en", "US", name, sizeof(name)) && *name)
                    description = g_utf8_make_valid(name, -1);
                close_profile(profile);
            }
        }
    }
    if (library) dlclose(library);
    g_free(bytes);
    return description ? description : g_strdup("Embedded ICC profile");
}


static GList *file_applications(GFile *file) {
    GFileInfo *info = g_file_query_info(file, G_FILE_ATTRIBUTE_STANDARD_CONTENT_TYPE, G_FILE_QUERY_INFO_NONE, NULL, NULL);
    if (!info) return NULL;
    const char *type = g_file_info_get_content_type(info);
    GList *apps = type ? g_app_info_get_all_for_type(type) : NULL;
    g_object_unref(info);
    return apps;
}

char **hdiff_file_applications(const char *path) {
    GFile *file = g_file_new_for_path(path);
    GList *apps = file_applications(file);
    GPtrArray *items = g_ptr_array_new_with_free_func(g_free);
    for (GList *it = apps; it && items->len < 24; it = it->next) {
        GAppInfo *app = G_APP_INFO(it->data);
        const char *identifier = g_app_info_get_id(app);
        if (!identifier || !g_app_info_should_show(app)) continue;
        g_ptr_array_add(items, g_strdup(identifier));
        g_ptr_array_add(items, g_strdup(g_app_info_get_display_name(app)));
    }
    g_ptr_array_add(items, NULL);
    g_list_free_full(apps, g_object_unref);
    g_object_unref(file);
    return (char **)g_ptr_array_free(items, FALSE);
}

int hdiff_launch_file_application(const char *path, const char *identifier) {
    GFile *file = g_file_new_for_path(path);
    GList *apps = file_applications(file);
    gboolean launched = FALSE;
    for (GList *it = apps; it; it = it->next) {
        GAppInfo *app = G_APP_INFO(it->data);
        if (g_strcmp0(g_app_info_get_id(app), identifier) != 0) continue;
        GList input = {file, NULL, NULL};
        launched = g_app_info_launch(app, &input, NULL, NULL);
        break;
    }
    g_list_free_full(apps, g_object_unref);
    g_object_unref(file);
    return launched;
}
