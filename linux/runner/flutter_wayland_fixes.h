#ifndef RUNNER_FLUTTER_WAYLAND_FIXES_H_
#define RUNNER_FLUTTER_WAYLAND_FIXES_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

// Works around two bugs in Flutter 3.50's Wayland renderer: a full window CPU repaint per frame,
// and the buffer scale not following the window to a monitor with another scale. See
// flutter_wayland_fixes.cc.
void flutter_wayland_fixes_install(GtkWindow* window, FlView* view);

#endif  // RUNNER_FLUTTER_WAYLAND_FIXES_H_
