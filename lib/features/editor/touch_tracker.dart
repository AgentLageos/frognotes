import 'package:flutter/gestures.dart';

/// The fingers on the screen, anywhere in the app: a page sees only the touches that land on
/// it, so a pinch with one finger on each page looks like a single finger to both.
///
/// Fed by a global pointer route, which runs after the widgets' own handlers for the same
/// event: in a page's pointer-down handler the new touch isn't counted yet.
class TouchTracker {
  static final Set<int> _touches = {};
  static bool _installed = false;

  static void ensureInstalled() {
    if (_installed) return;
    _installed = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute(_route);
  }

  static void _route(PointerEvent event) {
    if (event.kind != PointerDeviceKind.touch) return;
    if (event is PointerDownEvent) {
      _touches.add(event.pointer);
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _touches.remove(event.pointer);
    }
  }

  /// Whether a finger other than [pointer] is on the screen.
  static bool othersDown(int pointer) => _touches.any((p) => p != pointer);
}
