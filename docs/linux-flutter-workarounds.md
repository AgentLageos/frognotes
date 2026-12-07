# Linux: workarounds for Flutter bugs

The Linux runner works around two bugs in Flutter 3.50.1's Wayland renderer
(`FlViewRendererSubsurface`). Flutter itself is not patched: the workarounds live in the app's
runner and reach into Flutter's private internals at runtime. Remove them once Flutter fixes the
bugs (see [Removing them](#removing-them)).

All the code is in `linux/runner/flutter_wayland_fixes.cc`. It is active only on Wayland; on X11
nothing changes.

## What is replaced

### 1. Flutter's per-frame window redraw (ROADMAP R9-08)

| | |
|---|---|
| Flutter bug | After every frame, `redraw_cb()` in `fl_view_renderer_subsurface.cc` calls `gtk_widget_queue_draw()` on the renderer widget. GTK3 then repaints the whole window on the CPU into a new shm buffer, and the compositor uploads it again. Large windows drop to 20–30 fps. Draft report: [flutter-issue-subsurface-repaint.md](flutter-issue-subsurface-repaint.md). |
| What we replace | **`gtk_widget_queue_draw()` for the whole process.** The executable defines a function with that name; the dynamic linker binds Flutter's calls to it instead of GTK's. It passes every call on to the real GTK function (`dlsym(RTLD_NEXT, …)`), except calls for Flutter's renderer widget (type `FlViewRendererSubsurface`), which it drops. |
| What we change in Flutter | Flutter's Wayland subsurface is switched to desynchronized mode (`wl_subsurface_set_desync`), so frames show without a commit of the parent window. Flutter leaves it synchronized. |
| Off switch | `FROGNOTES_KEEP_FLUTTER_REDRAW=1` (for comparing frame rates). |

### 2. Buffer scale after a monitor change (ROADMAP R9-09, "Monitor change bug")

| | |
|---|---|
| Flutter bug | `fl_subsurface_egl.cc` calls `wl_surface_set_buffer_scale` only when it creates the subsurface. After the window moves to a monitor with another scale, only part of the picture is shown. Not reported to Flutter yet. |
| What we add | A handler for the window's `notify::scale-factor` signal. It writes the new scale into Flutter's private `FlSubsurfaceEGL.scale` field and calls `wl_surface_set_buffer_scale` on Flutter's subsurface. |
| Off switch | None. |

### Flutter internals we depend on

Flutter doesn't expose the subsurface, so the file mirrors these private structs of **Flutter
3.50.1**:

- `_FlViewRendererSubsurface` (`fl_view_renderer_subsurface.cc`): the fields after the parent
  instance, up to `frame_mutex`. We lock `frame_mutex` while touching the subsurface.
- `_FlSubsurfaceEGL` (`fl_subsurface_egl.cc`): `subsurface`, `scale`.
- `_FlSubsurface` (`fl_subsurface.cc`): `surface` (`wl_surface`), `subsurface` (`wl_subsurface`).

Every access is checked first (GObject type names and instance sizes, Wayland object classes). If
a check fails, both fixes switch off for the rest of the run and log once:

```
Flutter Wayland fixes disabled: <reason>
```

Flutter then behaves as it does without the fixes: no crash, but the slowdown and the monitor bug
come back.

## After a Flutter update

1. Start the app in a Wayland session and look for `Flutter Wayland fixes disabled` in the output.
   If it's there, Flutter's structs changed: check whether Flutter fixed the bugs (step 2); if not,
   update the mirrored structs in `flutter_wayland_fixes.cc` to the new Flutter source.
2. Check whether the bugs are fixed in Flutter's source
   (`engine/src/flutter/shell/platform/linux/`):
   - Fix 1 is no longer needed if `fl_view_renderer_subsurface.cc` no longer calls
     `gtk_widget_queue_draw()` per frame (`redraw_cb`), or the redraw no longer repaints the full
     window. To compare: maximize the editor on a large monitor, once normally and once with
     `FROGNOTES_KEEP_FLUTTER_REDRAW=1`. Same frame rate → no longer needed.
   - Fix 2 is no longer needed if Flutter updates the buffer scale when the scale factor changes
     (look for `wl_surface_set_buffer_scale` outside subsurface creation in `fl_subsurface_egl.cc`).
     To test: remove the fix, start the app on one monitor and move it to one with another scale.
     Picture whole → no longer needed.
3. If Flutter replaced the subsurface renderer altogether (no `FlViewRendererSubsurface` type),
   the fixes do nothing and can be removed.

## Removing them

Both fixes:

- Delete `linux/runner/flutter_wayland_fixes.cc` and `linux/runner/flutter_wayland_fixes.h`.
- `linux/runner/CMakeLists.txt`: remove `"flutter_wayland_fixes.cc"` from `add_executable` and the
  `wayland-client` lines (`pkg_check_modules(WAYLAND_CLIENT …)`, `target_link_libraries(… WAYLAND_CLIENT)`).
- `linux/runner/my_application.cc`: remove `#include "flutter_wayland_fixes.h"` and the call
  `flutter_wayland_fixes_install(window, view);`.
- Update ROADMAP R9-08 / R9-09 and this page.

Only one fix:

- Fix 1: remove the `gtk_widget_queue_draw` definition, `real_queue_draw`, `skip_redraw_enabled`,
  `desync_subsurface`, `skip_renderer_redraw` and the `FROGNOTES_KEEP_FLUTTER_REDRAW` check.
- Fix 2: remove `update_scale`, `find_renderer`, `on_scale_factor_changed` and the
  `g_signal_connect_object(… "notify::scale-factor" …)` call.

Not part of these workarounds: `disable_event_compression` in `my_application.cc` is a GTK
setting the app needs regardless of the Flutter version (stylus points, R9-09). Keep it.
