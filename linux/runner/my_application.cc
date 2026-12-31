#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#ifdef GDK_WINDOWING_X11
#include <gdk/gdkx.h>
#endif

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

static GtkCssProvider* g_header_css = nullptr;
static GtkWidget* g_header_bar = nullptr;

// Called when Dart invokes my_tg_todo_list/clipboard.
static void clipboard_get_file_cb(GtkClipboard* clipboard,
                                  GtkSelectionData* selection_data,
                                  guint info,
                                  gpointer user_data) {
  const gchar* uri = static_cast<const gchar*>(user_data);
  if (info == 1) {
    g_autofree gchar* gnome_data = g_strdup_printf("copy\n%s", uri);
    gtk_selection_data_set(
        selection_data,
        gdk_atom_intern_static_string("x-special/gnome-copied-files"), 8,
        reinterpret_cast<const guchar*>(gnome_data), strlen(gnome_data));
  } else {
    gchar* uris[] = {const_cast<gchar*>(uri), nullptr};
    gtk_selection_data_set_uris(selection_data, uris);
  }
}

static void clipboard_clear_file_cb(GtkClipboard* clipboard,
                                    gpointer user_data) {
  g_free(user_data);
}

static void clipboard_method_call_cb(FlMethodChannel* channel,
                                     FlMethodCall* method_call,
                                     gpointer user_data) {
  const gchar* method = fl_method_call_get_name(method_call);
  FlValue* args = fl_method_call_get_args(method_call);

  if (g_strcmp0(method, "setTitleBarColor") == 0) {
    FlValue* bg_val =
        (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP)
            ? fl_value_lookup_string(args, "bg")
            : nullptr;
    FlValue* fg_val =
        (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP)
            ? fl_value_lookup_string(args, "fg")
            : nullptr;
    if (bg_val && fg_val &&
        fl_value_get_type(bg_val) == FL_VALUE_TYPE_STRING &&
        fl_value_get_type(fg_val) == FL_VALUE_TYPE_STRING &&
        g_header_css != nullptr) {
      const gchar* bg = fl_value_get_string(bg_val);
      const gchar* fg = fl_value_get_string(fg_val);
      g_autofree gchar* css = g_strdup_printf(
          "window.background { background-color: transparent; } "
          "window.csd decoration { border-radius: 12px; } "
          "headerbar { background-color: %s; background-image: none; color: %s; "
          "border-bottom: none; box-shadow: none; } "
          "headerbar .title, headerbar button, headerbar label { color: %s; }",
          bg, fg, fg);
      gtk_css_provider_load_from_data(g_header_css, css, -1, nullptr);
    }
    g_autoptr(FlValue) ok = fl_value_new_bool(TRUE);
    fl_method_call_respond_success(method_call, ok, nullptr);
    return;
  }

  FlValue* path_val =
      (args && fl_value_get_type(args) == FL_VALUE_TYPE_MAP)
          ? fl_value_lookup_string(args, "path")
          : nullptr;
  if (!path_val || fl_value_get_type(path_val) != FL_VALUE_TYPE_STRING) {
    fl_method_call_respond_error(method_call, "BAD_ARGS", "Missing path",
                                 nullptr, nullptr);
    return;
  }
  const gchar* path = fl_value_get_string(path_val);
  GtkClipboard* cb = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);

  if (g_strcmp0(method, "copyImage") == 0) {
    g_autoptr(GError) err = nullptr;
    g_autoptr(GdkPixbuf) pixbuf = gdk_pixbuf_new_from_file(path, &err);
    if (!pixbuf) {
      fl_method_call_respond_error(
          method_call, "IMAGE_ERR",
          err ? err->message : "Failed to load image", nullptr, nullptr);
      return;
    }
    gtk_clipboard_set_image(cb, pixbuf);
    gtk_clipboard_store(cb);
    g_autoptr(FlValue) ok = fl_value_new_bool(TRUE);
    fl_method_call_respond_success(method_call, ok, nullptr);
    return;
  }

  if (g_strcmp0(method, "copyFile") == 0) {
    g_autoptr(GError) err = nullptr;
    gchar* uri = g_filename_to_uri(path, nullptr, &err);
    if (!uri) {
      fl_method_call_respond_error(
          method_call, "URI_ERR",
          err ? err->message : "Failed to convert path to URI", nullptr,
          nullptr);
      return;
    }
    GtkTargetEntry targets[] = {
        {const_cast<gchar*>("text/uri-list"), 0, 0},
        {const_cast<gchar*>("x-special/gnome-copied-files"), 0, 1},
    };
    if (!gtk_clipboard_set_with_data(cb, targets, 2, clipboard_get_file_cb,
                                     clipboard_clear_file_cb, uri)) {
      g_free(uri);
      fl_method_call_respond_error(method_call, "CLIP_ERR",
                                   "Failed to set clipboard file", nullptr,
                                   nullptr);
      return;
    }
    gtk_clipboard_store(cb);
    g_autoptr(FlValue) ok = fl_value_new_bool(TRUE);
    fl_method_call_respond_success(method_call, ok, nullptr);
    return;
  }

  fl_method_call_respond_not_implemented(method_call, nullptr);
}

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));

  GdkScreen* rgba_screen = gtk_window_get_screen(window);
  GdkVisual* rgba_visual = gdk_screen_get_rgba_visual(rgba_screen);
  if (rgba_visual != nullptr && gdk_screen_is_composited(rgba_screen)) {
    gtk_widget_set_visual(GTK_WIDGET(window), rgba_visual);
  }

  // Use a header bar when running in GNOME as this is the common style used
  // by applications and is the setup most users will be using (e.g. Ubuntu
  // desktop).
  // If running on X and not using GNOME then just use a traditional title bar
  // in case the window manager does more exotic layout, e.g. tiling.
  // If running on Wayland assume the header bar will work (may need changing
  // if future cases occur).
  gboolean use_header_bar = TRUE;
#ifdef GDK_WINDOWING_X11
  GdkScreen* screen = gtk_window_get_screen(window);
  if (GDK_IS_X11_SCREEN(screen)) {
    const gchar* wm_name = gdk_x11_screen_get_window_manager_name(screen);
    if (g_strcmp0(wm_name, "GNOME Shell") != 0) {
      use_header_bar = FALSE;
    }
  }
#endif
  if (use_header_bar) {
    GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
    g_header_bar = GTK_WIDGET(header_bar);
    gtk_widget_show(g_header_bar);
    gtk_header_bar_set_title(header_bar, "To Do TG");
    gtk_header_bar_set_show_close_button(header_bar, TRUE);
    gtk_window_set_titlebar(window, g_header_bar);
    if (g_header_css == nullptr) {
      g_header_css = gtk_css_provider_new();
      gtk_style_context_add_provider_for_screen(
          gtk_window_get_screen(window), GTK_STYLE_PROVIDER(g_header_css),
          GTK_STYLE_PROVIDER_PRIORITY_APPLICATION);
    }
  } else {
    gtk_window_set_title(window, "To Do TG");
  }
  gtk_window_set_icon_name(window, "my_tg_todo_list");

  gtk_window_set_default_size(window, 1280, 720);

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Transparent background so bottom window corners can be rounded cleanly.
  gdk_rgba_parse(&background_color, "#00000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) clip_codec = fl_standard_method_codec_new();
  FlMethodChannel* clip_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "my_tg_todo_list/clipboard", FL_METHOD_CODEC(clip_codec));
  fl_method_channel_set_method_call_handler(
      clip_channel, clipboard_method_call_cb, nullptr, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Strip out the first argument as it is the binary name.
  self->dart_entrypoint_arguments = g_strdupv(*arguments + 1);

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  g_application_activate(application);
  *exit_status = 0;

  return TRUE;
}

// Implements GApplication::startup.
static void my_application_startup(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application startup.

  G_APPLICATION_CLASS(my_application_parent_class)->startup(application);
}

// Implements GApplication::shutdown.
static void my_application_shutdown(GApplication* application) {
  // MyApplication* self = MY_APPLICATION(object);

  // Perform any actions required at application shutdown.

  G_APPLICATION_CLASS(my_application_parent_class)->shutdown(application);
}

// Implements GObject::dispose.
static void my_application_dispose(GObject* object) {
  MyApplication* self = MY_APPLICATION(object);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_NON_UNIQUE, nullptr));
}
