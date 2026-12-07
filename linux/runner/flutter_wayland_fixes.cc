#include "flutter_wayland_fixes.h"

#include <dlfcn.h>
#include <gdk/gdk.h>
#ifdef GDK_WINDOWING_WAYLAND
#include <gdk/gdkwayland.h>
#include <wayland-client.h>
#endif

#include <cstdint>

// Workarounds for two bugs in Flutter 3.50's Wayland renderer (FlViewRendererSubsurface), which
// draws each frame into a Wayland subsurface of the GTK window (ROADMAP R9-08, R9-09).
//
// 1. Full window repaint per frame (R9-08, R9-09; docs/flutter-issue-subsurface-repaint.md).
//    After presenting a frame, Flutter calls gtk_widget_queue_draw() on the renderer widget
//    (redraw_cb in fl_view_renderer_subsurface.cc). The subsurface is in synchronized mode, so its
//    frame only shows once the parent surface commits, and that redraw is what makes GTK commit.
//    But GTK3 repaints the whole widget on the CPU into a new window sized shm buffer for it,
//    which the compositor then uploads again: every frame, growing with the window size. Fix:
//    switch the subsurface to desynchronized mode (each frame shows as soon as Flutter commits
//    it) and drop Flutter's redraw of the renderer widget. This file defines
//    gtk_widget_queue_draw() itself; the dynamic linker binds Flutter's (and GTK's) calls to this
//    definition in the executable, which passes every call on to GTK except that one.
//    FROGNOTES_KEEP_FLUTTER_REDRAW=1 turns this fix off, for comparisons.
//
// 2. Buffer scale not updated (R9-09, "Monitor change bug"). Flutter sets the subsurface's buffer
//    scale only when it creates the subsurface. After the window moves to a monitor with another
//    scale, Flutter renders at the new scale but the compositor still reads the buffer at the old
//    one, so only part of the picture is shown. Fix: set the new scale when the window's changes.
//
// Flutter doesn't expose the subsurface, so this mirrors the private structs of Flutter 3.50.1
// (engine/src/flutter/shell/platform/linux/fl_view_renderer_subsurface.cc, fl_subsurface_egl.cc,
// fl_subsurface.cc). Every access is checked (GObject type names and instance sizes, the Wayland
// object classes); if a Flutter update changes these structs, the fixes log a warning and do
// nothing, and Flutter behaves as it does without them. Remove this file once Flutter fixes both;
// docs/linux-flutter-workarounds.md lists what to check after a Flutter update and what to remove.

namespace {

using QueueDrawFunc = void (*)(GtkWidget*);

QueueDrawFunc real_queue_draw() {
  static QueueDrawFunc func =
      reinterpret_cast<QueueDrawFunc>(dlsym(RTLD_NEXT, "gtk_widget_queue_draw"));
  return func;
}

#ifdef GDK_WINDOWING_WAYLAND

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

// FALSE once a layout check failed: the fixes are off from then on.
gboolean layout_ok = TRUE;

// TRUE when fix 1 is on (Wayland, not turned off by the environment variable).
gboolean skip_redraw_enabled = FALSE;

// The subsurface last switched to desynchronized mode. Only compared, never dereferenced.
const void* desync_subsurface = nullptr;

void disable(const char* reason) {
  if (layout_ok) {
    g_warning("Flutter Wayland fixes disabled: %s", reason);
    layout_ok = FALSE;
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

gboolean has_proxy_class(void* proxy, const char* class_name) {
  return proxy != nullptr &&
         g_strcmp0(wl_proxy_get_class(static_cast<wl_proxy*>(proxy)), class_name) == 0;
}

GType renderer_type() {
  static GType type = 0;
  if (type == 0) {
    type = g_type_from_name("FlViewRendererSubsurface");  // 0 until Flutter registers it
  }
  return type;
}

gboolean is_renderer(GtkWidget* widget) {
  GType type = renderer_type();
  return type != 0 && widget != nullptr && G_TYPE_CHECK_INSTANCE_TYPE(widget, type);
}

// The renderer's fields, or null if the struct layout isn't the expected one.
RendererSubsurfaceFields* renderer_fields(GtkWidget* renderer) {
  if (!layout_ok) {
    return nullptr;
  }
  GType type = G_OBJECT_TYPE(renderer);
  guint parent_size = instance_size(g_type_parent(type));
  if (parent_size == 0 || instance_size(type) != parent_size + sizeof(RendererSubsurfaceFields)) {
    disable("FlViewRendererSubsurface layout changed");
    return nullptr;
  }
  return reinterpret_cast<RendererSubsurfaceFields*>(reinterpret_cast<char*>(renderer) +
                                                     parent_size);
}

// Calls `action` with the renderer's checked subsurface objects, under Flutter's frame mutex (the
// raster thread presents frames under it, using these objects). Returns FALSE if there is no
// subsurface (renderer not realized) or the layout isn't the expected one.
template <typename Action>
gboolean with_subsurface(GtkWidget* renderer, Action action) {
  RendererSubsurfaceFields* fields = renderer_fields(renderer);
  if (fields == nullptr) {
    return FALSE;
  }
  gboolean done = FALSE;
  g_mutex_lock(&fields->frame_mutex);
  GObject* egl_object = fields->egl;
  GObject* subsurface_object = fields->subsurface;
  if (egl_object != nullptr && subsurface_object != nullptr) {
    auto* egl = reinterpret_cast<SubsurfaceEGLMirror*>(egl_object);
    auto* subsurface = reinterpret_cast<SubsurfaceMirror*>(subsurface_object);
    if (!has_type(egl_object, "FlSubsurfaceEGL", sizeof(SubsurfaceEGLMirror)) ||
        !has_type(subsurface_object, "FlSubsurface", sizeof(SubsurfaceMirror)) ||
        egl->subsurface != subsurface_object || egl->scale < 1 || egl->scale > 8 ||
        !has_proxy_class(subsurface->surface, "wl_surface") ||
        !has_proxy_class(subsurface->subsurface, "wl_subsurface")) {
      disable("FlSubsurfaceEGL or FlSubsurface layout changed");
    } else {
      action(egl, subsurface);
      done = TRUE;
    }
  }
  g_mutex_unlock(&fields->frame_mutex);
  return done;
}

// Fix 1: returns TRUE if this redraw of the renderer can be dropped.
gboolean skip_renderer_redraw(GtkWidget* renderer) {
  gboolean was_desync = FALSE;
  gboolean ok = with_subsurface(renderer, [&](SubsurfaceEGLMirror*, SubsurfaceMirror* s) {
    if (desync_subsurface == s->subsurface) {
      was_desync = TRUE;
    } else {
      // A new subsurface (first frame, or Flutter made a new one after the window was hidden).
      wl_subsurface_set_desync(s->subsurface);
      desync_subsurface = s->subsurface;
    }
  });
  // On the first frame of a new subsurface, let the redraw through once: the parent commit applies
  // whatever the subsurface cached while it was still synchronized.
  return ok && was_desync;
}

// Fix 2.
void update_scale(GtkWidget* renderer) {
  gint scale = gtk_widget_get_scale_factor(renderer);
  with_subsurface(renderer, [&](SubsurfaceEGLMirror* egl, SubsurfaceMirror* s) {
    if (egl->scale != scale) {
      // Applied with the next frame Flutter commits; Flutter rounds that frame's buffer size to a
      // multiple of egl->scale, as Wayland requires.
      egl->scale = scale;
      wl_surface_set_buffer_scale(s->surface, scale);
    }
  });
}

void find_renderer(GtkWidget* widget, gpointer user_data) {
  GtkWidget** result = static_cast<GtkWidget**>(user_data);
  if (*result != nullptr) {
    return;
  }
  if (is_renderer(widget)) {
    *result = widget;
    return;
  }
  if (GTK_IS_CONTAINER(widget)) {
    gtk_container_forall(GTK_CONTAINER(widget), find_renderer, user_data);
  }
}

void on_scale_factor_changed(GtkWidget* window, GParamSpec* pspec, gpointer view) {
  GtkWidget* renderer = nullptr;
  find_renderer(GTK_WIDGET(view), &renderer);
  if (renderer != nullptr) {
    update_scale(renderer);
  }
}

#endif  // GDK_WINDOWING_WAYLAND

}  // namespace

// Replaces GTK's gtk_widget_queue_draw for the whole process (fix 1).
extern "C" __attribute__((visibility("default"))) void gtk_widget_queue_draw(GtkWidget* widget) {
#ifdef GDK_WINDOWING_WAYLAND
  if (skip_redraw_enabled && is_renderer(widget) && skip_renderer_redraw(widget)) {
    return;
  }
#endif
  QueueDrawFunc real = real_queue_draw();
  if (real != nullptr) {
    real(widget);
  }
}

void flutter_wayland_fixes_install(GtkWindow* window, FlView* view) {
#ifdef GDK_WINDOWING_WAYLAND
  if (!GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(GTK_WIDGET(window)))) {
    return;
  }
  if (real_queue_draw() == nullptr) {
    g_warning("Flutter Wayland fixes disabled: gtk_widget_queue_draw not found");
    return;
  }
  skip_redraw_enabled = g_strcmp0(g_getenv("FROGNOTES_KEEP_FLUTTER_REDRAW"), "1") != 0;
  g_signal_connect_object(window, "notify::scale-factor", G_CALLBACK(on_scale_factor_changed),
                          view, G_CONNECT_DEFAULT);
#endif
}
