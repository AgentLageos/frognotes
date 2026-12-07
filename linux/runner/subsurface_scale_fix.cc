#include "subsurface_scale_fix.h"

#include <gdk/gdk.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#include <wayland-client.h>
#endif

#include <cstdint>
#include <cstring>

// Workaround for a Flutter 3.50 bug (ROADMAP R9-09, "Monitor change bug").
//
// On Wayland, Flutter draws into its own subsurface (FlViewRendererSubsurface). It sets that
// subsurface's buffer scale only once, when it creates it (fl_subsurface_egl.cc, setup()). After
// the window moves to a monitor with a different scale, Flutter renders at the new scale but the
// compositor still reads the buffer at the old one: on a scale 2 monitor the picture is drawn
// twice as large and only its top left part is visible.
//
// Flutter doesn't expose the subsurface, so this mirrors the private structs of Flutter 3.50.1
// (engine/src/flutter/shell/platform/linux/fl_view_renderer_subsurface.cc, fl_subsurface_egl.cc,
// fl_subsurface.cc) and, when the scale changes, sets the new buffer scale and the scale Flutter
// rounds its buffer sizes to. Every step is checked (GObject type names and instance sizes, the
// Wayland object class), so if a Flutter update changes these structs the workaround logs a
// warning and does nothing. Remove it once Flutter fixes the bug.

#ifdef GDK_WINDOWING_WAYLAND
namespace {

// Fields of _FlViewRendererSubsurface after its FlViewRenderer parent instance.
struct RendererSubsurfaceFields {
  GObject* engine;
  gboolean sized_to_content;
  GObject* subsurface;  // FlSubsurface*
  struct wl_surface* parent_surface;
  uint32_t parent_surface_id;
  GObject* egl;  // FlSubsurfaceEGL*
  GObject* compositor;
  GObject* framebuffer;
  GObject* task_runner;
  GMutex frame_mutex;
};

struct SubsurfaceEGLMirror {
  GObject parent_instance;
  GObject* opengl_manager;
  GObject* subsurface;  // FlSubsurface*
  void* egl_window;
  void* egl_context;
  void* egl_surface;
  gboolean can_blit;
  guint read_framebuffer;
  void* shader;
  gint scale;
  size_t window_width;
  size_t window_height;
  size_t buffer_width;
  size_t buffer_height;
};

struct SubsurfaceMirror {
  GObject parent_instance;
  struct wl_surface* surface;
  struct wl_subsurface* subsurface;
};

gboolean warned = FALSE;

void warn_once(const char* message) {
  if (!warned) {
    g_warning("subsurface scale fix disabled: %s", message);
    warned = TRUE;
  }
}

guint instance_size(GType type) {
  GTypeQuery query;
  g_type_query(type, &query);
  return query.instance_size;
}

gboolean has_type(gpointer object, const char* type_name, guint size) {
  return object != nullptr && G_IS_OBJECT(object) &&
         g_strcmp0(G_OBJECT_TYPE_NAME(object), type_name) == 0 &&
         instance_size(G_OBJECT_TYPE(object)) == size;
}

void find_renderer(GtkWidget* widget, gpointer user_data) {
  GtkWidget** result = static_cast<GtkWidget**>(user_data);
  if (*result != nullptr) {
    return;
  }
  if (g_strcmp0(G_OBJECT_TYPE_NAME(widget), "FlViewRendererSubsurface") == 0) {
    *result = widget;
    return;
  }
  if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), find_renderer, user_data);
  }
}

void update_scale(GtkWidget* view) {
  GtkWidget* renderer = nullptr;
  find_renderer(view, &renderer);
  if (renderer == nullptr) {
    return;  // other renderer (X11, software): not affected
  }

  GType renderer_type = G_OBJECT_TYPE(renderer);
  guint parent_size = instance_size(g_type_parent(renderer_type));
  if (parent_size == 0 ||
      instance_size(renderer_type) != parent_size + sizeof(RendererSubsurfaceFields)) {
    warn_once("FlViewRendererSubsurface layout changed");
    return;
  }
  auto* fields = reinterpret_cast<RendererSubsurfaceFields*>(
      reinterpret_cast<char*>(renderer) + parent_size);

  gint scale = gtk_widget_get_scale_factor(renderer);

  // The raster thread presents frames under frame_mutex, using these objects.
  g_mutex_lock(&fields->frame_mutex);
  GObject* egl_object = fields->egl;
  GObject* subsurface_object = fields->subsurface;
  if (egl_object == nullptr || subsurface_object == nullptr) {
    g_mutex_unlock(&fields->frame_mutex);
    return;  // not realized; a new subsurface gets the current scale
  }
  if (!has_type(egl_object, "FlSubsurfaceEGL", sizeof(SubsurfaceEGLMirror)) ||
      !has_type(subsurface_object, "FlSubsurface", sizeof(SubsurfaceMirror))) {
    g_mutex_unlock(&fields->frame_mutex);
    warn_once("FlSubsurfaceEGL or FlSubsurface layout changed");
    return;
  }
  auto* egl = reinterpret_cast<SubsurfaceEGLMirror*>(egl_object);
  auto* subsurface = reinterpret_cast<SubsurfaceMirror*>(subsurface_object);
  if (egl->subsurface != subsurface_object || subsurface->surface == nullptr ||
      g_strcmp0(wl_proxy_get_class(reinterpret_cast<wl_proxy*>(subsurface->surface)),
                "wl_surface") != 0 ||
      egl->scale < 1 || egl->scale > 8) {
    g_mutex_unlock(&fields->frame_mutex);
    warn_once("unexpected subsurface state");
    return;
  }

  if (egl->scale != scale) {
    // Applied with the next commit, i.e. the next frame Flutter presents. Flutter rounds that
    // frame's buffer size to a multiple of egl->scale, as Wayland requires.
    egl->scale = scale;
    wl_surface_set_buffer_scale(subsurface->surface, scale);
  }
  g_mutex_unlock(&fields->frame_mutex);
}

void on_scale_factor_changed(GtkWidget* window, GParamSpec* pspec, gpointer view) {
  update_scale(GTK_WIDGET(view));
}

}  // namespace
#endif

void subsurface_scale_fix_install(GtkWindow* window, FlView* view) {
#ifdef GDK_WINDOWING_WAYLAND
  if (!GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(GTK_WIDGET(window)))) {
    return;
  }
  g_signal_connect_object(window, "notify::scale-factor", G_CALLBACK(on_scale_factor_changed),
                          view, G_CONNECT_DEFAULT);
#endif
}
