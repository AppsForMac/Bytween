#include "my_application.h"

#include <flutter_linux/flutter_linux.h>
#include <string.h>

#include "flutter/generated_plugin_registrant.h"

struct _MyApplication {
  GtkApplication parent_instance;
  char** dart_entrypoint_arguments;
  FlMethodChannel* attention_channel;
  FlMethodChannel* fullscreen_channel;
  FlMethodChannel* files_channel;
  GPtrArray* shared_paths;
  gboolean rejected_share;
};

G_DEFINE_TYPE(MyApplication, my_application, GTK_TYPE_APPLICATION)

// Called when first Flutter frame received.
static void first_frame_cb(MyApplication* self, FlView* view) {
  gtk_widget_show(gtk_widget_get_toplevel(GTK_WIDGET(view)));
}

// Urgency hint and focus for incoming requests. The dock badge is not
// portable on Linux, so setBadge only clears the urgency hint.
static void attention_cb(FlMethodChannel* channel, FlMethodCall* call,
                         gpointer user_data) {
  GtkWindow* window = GTK_WINDOW(user_data);
  const gchar* method = fl_method_call_get_name(call);
  FlValue* args = fl_method_call_get_args(call);
  if (strcmp(method, "setBadge") == 0) {
    if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_INT &&
        fl_value_get_int(args) <= 0) {
      gtk_window_set_urgency_hint(window, FALSE);
    }
  } else if (strcmp(method, "requestAttention") == 0) {
    if (!gtk_window_is_active(window)) {
      gtk_window_set_urgency_hint(window, TRUE);
    }
  } else if (strcmp(method, "focus") == 0) {
    gtk_window_set_urgency_hint(window, FALSE);
    gtk_window_present(window);
  } else {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  fl_method_call_respond_success(call, nullptr, nullptr);
}

// Real full screen for the media viewers: set(bool) returns whether the
// window was full screen before.
static void fullscreen_cb(FlMethodChannel* channel, FlMethodCall* call,
                          gpointer user_data) {
  GtkWindow* window = GTK_WINDOW(user_data);
  if (strcmp(fl_method_call_get_name(call), "set") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  FlValue* args = fl_method_call_get_args(call);
  gboolean enable = args != nullptr &&
                    fl_value_get_type(args) == FL_VALUE_TYPE_BOOL &&
                    fl_value_get_bool(args);
  GdkWindow* gdk = gtk_widget_get_window(GTK_WIDGET(window));
  gboolean was = gdk != nullptr && (gdk_window_get_state(gdk) &
                                    GDK_WINDOW_STATE_FULLSCREEN) != 0;
  if (enable && !was) gtk_window_fullscreen(window);
  if (!enable && was) gtk_window_unfullscreen(window);
  g_autoptr(FlValue) reply = fl_value_new_bool(was);
  fl_method_call_respond_success(call, reply, nullptr);
}

// Keep complete selections until Flutter asks for them. A cold start can
// receive an open event before the engine or its Dart handler exists.
static constexpr guint kMaxSharedPaths = 1024;

static gboolean queue_share(GPtrArray* pending, GFile** files, gint count) {
  if (count <= 0 || static_cast<guint>(count) > kMaxSharedPaths - pending->len) {
    return FALSE;
  }
  g_autoptr(GPtrArray) paths = g_ptr_array_new_with_free_func(g_free);
  for (int i = 0; i < count; ++i) {
    g_autofree gchar* path = g_file_get_path(files[i]);
    if (!path || !g_path_is_absolute(path) || !g_utf8_validate(path, -1, nullptr)) {
      return FALSE;
    }
    g_ptr_array_add(paths, g_steal_pointer(&path));
  }
  g_ptr_array_extend_and_steal(pending, g_steal_pointer(&paths));
  return TRUE;
}

static void files_cb(FlMethodChannel* channel, FlMethodCall* call,
                     gpointer user_data) {
  MyApplication* self = MY_APPLICATION(user_data);
  if (strcmp(fl_method_call_get_name(call), "takeSharedItems") != 0) {
    fl_method_call_respond_not_implemented(call, nullptr);
    return;
  }
  if (self->rejected_share) {
    self->rejected_share = FALSE;
    fl_method_call_respond_error(call, "invalid_selection",
        "Select up to 1024 local files or folders with UTF-8 names.",
        nullptr, nullptr);
    if (self->shared_paths->len > 0) {
      fl_method_channel_invoke_method(channel, "shareAvailable", nullptr,
                                      nullptr, nullptr, nullptr);
    }
    return;
  }
  g_autoptr(FlValue) result = fl_value_new_map();
  FlValue* paths = fl_value_new_list();
  for (guint i = 0; i < self->shared_paths->len; ++i) {
    auto* path = static_cast<const gchar*>(g_ptr_array_index(self->shared_paths, i));
    fl_value_append_take(paths, fl_value_new_string(path));
  }
  fl_value_set_string_take(result, "paths", paths);
  if (fl_method_call_respond_success(call, result, nullptr)) {
    g_ptr_array_set_size(self->shared_paths, 0);
  }
}

static void my_application_open(GApplication* application, GFile** files,
                                gint count, const gchar* hint) {
  MyApplication* self = MY_APPLICATION(application);
  if (!queue_share(self->shared_paths, files, count)) self->rejected_share = TRUE;
  const bool running = self->files_channel != nullptr;
  g_application_activate(application);
  if (running) {
    fl_method_channel_invoke_method(self->files_channel, "shareAvailable",
                                    nullptr, nullptr, nullptr, nullptr);
  }
}

// Implements GApplication::activate.
static void my_application_activate(GApplication* application) {
  MyApplication* self = MY_APPLICATION(application);

  GtkWindow* existing = gtk_application_get_active_window(GTK_APPLICATION(self));
  if (!existing) {
    GList* windows = gtk_application_get_windows(GTK_APPLICATION(self));
    if (windows) existing = GTK_WINDOW(windows->data);
  }
  if (existing) {
    gtk_window_present(existing);
    return;
  }
  GtkWindow* window =
      GTK_WINDOW(gtk_application_window_new(GTK_APPLICATION(application)));
  gtk_window_set_default_size(window, 1280, 720);

  // If you want to use a header bar, uncomment the following lines.
  // Header bars are commonly used in GNOME based desktop environments and
  // allow additional widgets to be added to the title bar.
  // See https://docs.gtk.org/gtk3/class.HeaderBar.html
  // GtkHeaderBar* header_bar = GTK_HEADER_BAR(gtk_header_bar_new());
  // gtk_widget_show(GTK_WIDGET(header_bar));
  // gtk_header_bar_set_show_close_button(header_bar, TRUE);
  // gtk_window_set_titlebar(window, GTK_WIDGET(header_bar));

  gtk_window_set_title(window, "Bytween");

  g_autoptr(FlDartProject) project = fl_dart_project_new();
  // Use the OpenGL Skia path by default. Avoid multisampling the entire
  // desktop surface on every scroll, particularly with Mesa llvmpipe.
  // Keep the previous backend selectable for driver-specific problems.
  fl_dart_project_set_enable_impeller(
      project, g_strcmp0(g_getenv("BYTWEEN_IMPELLER"), "1") == 0);
  fl_dart_project_set_dart_entrypoint_arguments(
      project, self->dart_entrypoint_arguments);

  FlView* view = fl_view_new(project);
  GdkRGBA background_color;
  // Background defaults to black, override it here if necessary, e.g. #00000000
  // for transparent.
  gdk_rgba_parse(&background_color, "#000000");
  fl_view_set_background_color(view, &background_color);
  gtk_widget_show(GTK_WIDGET(view));
  gtk_container_add(GTK_CONTAINER(window), GTK_WIDGET(view));

  // Show the window when Flutter renders.
  // Requires the view to be realized so we can start rendering.
  g_signal_connect_swapped(view, "first-frame", G_CALLBACK(first_frame_cb),
                           self);
  gtk_widget_realize(GTK_WIDGET(view));

  fl_register_plugins(FL_PLUGIN_REGISTRY(view));

  g_autoptr(FlStandardMethodCodec) codec = fl_standard_method_codec_new();
  g_clear_object(&self->files_channel);
  self->files_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "io.github.appsformac.bytween/files", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->files_channel, files_cb, self,
                                            nullptr);
  g_clear_object(&self->attention_channel);
  self->attention_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "io.github.appsformac.bytween/attention", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->attention_channel,
                                            attention_cb, window, nullptr);
  g_clear_object(&self->fullscreen_channel);
  self->fullscreen_channel = fl_method_channel_new(
      fl_engine_get_binary_messenger(fl_view_get_engine(view)),
      "io.github.appsformac.bytween/fullscreen", FL_METHOD_CODEC(codec));
  fl_method_channel_set_method_call_handler(self->fullscreen_channel,
                                            fullscreen_cb, window, nullptr);

  gtk_widget_grab_focus(GTK_WIDGET(view));
}

// Implements GApplication::local_command_line.
static gboolean my_application_local_command_line(GApplication* application,
                                                  gchar*** arguments,
                                                  int* exit_status) {
  MyApplication* self = MY_APPLICATION(application);
  // Menu launchers use %F, which supplies a separate absolute path per item.
  // Keep filenames away from both shell parsing and Flutter engine flags.
  gchar** args = *arguments + 1;
  const bool share = g_strcmp0(args[0], "--share") == 0;
  g_autoptr(GPtrArray) files = g_ptr_array_new_with_free_func(g_object_unref);
  if (share) {
    for (guint i = 1; args[i]; ++i) {
      if (!g_path_is_absolute(args[i]) || !g_utf8_validate(args[i], -1, nullptr)) {
        g_printerr("Bytween needs absolute local paths with UTF-8 names.\n");
        *exit_status = 1;
        return TRUE;
      }
      g_ptr_array_add(files, g_file_new_for_path(args[i]));
    }
    if (files->len == 0) {
      *exit_status = 1;
      return TRUE;
    }
  } else {
    self->dart_entrypoint_arguments = g_strdupv(args);
  }

  g_autoptr(GError) error = nullptr;
  if (!g_application_register(application, nullptr, &error)) {
    g_warning("Failed to register: %s", error->message);
    *exit_status = 1;
    return TRUE;
  }

  if (share) {
    g_application_open(application, reinterpret_cast<GFile**>(files->pdata),
                       static_cast<gint>(files->len), "");
  } else {
    g_application_activate(application);
  }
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
  g_clear_object(&self->files_channel);
  g_clear_pointer(&self->shared_paths, g_ptr_array_unref);
  g_clear_pointer(&self->dart_entrypoint_arguments, g_strfreev);
  g_clear_object(&self->attention_channel);
  g_clear_object(&self->fullscreen_channel);
  G_OBJECT_CLASS(my_application_parent_class)->dispose(object);
}

static void my_application_class_init(MyApplicationClass* klass) {
  G_APPLICATION_CLASS(klass)->open = my_application_open;
  G_APPLICATION_CLASS(klass)->activate = my_application_activate;
  G_APPLICATION_CLASS(klass)->local_command_line =
      my_application_local_command_line;
  G_APPLICATION_CLASS(klass)->startup = my_application_startup;
  G_APPLICATION_CLASS(klass)->shutdown = my_application_shutdown;
  G_OBJECT_CLASS(klass)->dispose = my_application_dispose;
}

static void my_application_init(MyApplication* self) {
  self->shared_paths = g_ptr_array_new_with_free_func(g_free);
}

MyApplication* my_application_new() {
  // Set the program name to the application ID, which helps various systems
  // like GTK and desktop environments map this running application to its
  // corresponding .desktop file. This ensures better integration by allowing
  // the application to be recognized beyond its binary name.
  g_set_prgname(APPLICATION_ID);

  return MY_APPLICATION(g_object_new(my_application_get_type(),
                                     "application-id", APPLICATION_ID, "flags",
                                     G_APPLICATION_HANDLES_OPEN, nullptr));
}
