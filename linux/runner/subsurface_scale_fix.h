#ifndef RUNNER_SUBSURFACE_SCALE_FIX_H_
#define RUNNER_SUBSURFACE_SCALE_FIX_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Keeps the buffer scale of Flutter's Wayland subsurface in step with the window's scale when the
// window moves between monitors (Flutter 3.50 bug, see subsurface_scale_fix.cc).
void subsurface_scale_fix_install(GtkWindow* window, FlView* view);

#endif  // RUNNER_SUBSURFACE_SCALE_FIX_H_
