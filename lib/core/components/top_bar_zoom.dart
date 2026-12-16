import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/global_providers.dart';

/// Zooms a top bar (tab strip, file manager and editor bars) by the "top bar size" setting:
/// icons, text, paddings and touch targets all grow together, the bar takes the full width.
///
/// The child is laid out at width/scale and painted scaled up, so its code keeps its sizes in
/// unscaled units. The MediaQuery below is scaled down to match (safe area padding, screen size).
class TopBarZoom extends ConsumerWidget {
  const TopBarZoom({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scale = ref.watch(settingsProvider.select((s) => s.topBarScale));
    if (scale == 1) return child;
    final mq = MediaQuery.of(context);
    return _Zoom(
      scale: scale,
      child: MediaQuery(
        data: mq.copyWith(
          size: mq.size / scale,
          padding: mq.padding / scale,
          viewPadding: mq.viewPadding / scale,
          viewInsets: mq.viewInsets / scale,
        ),
        child: child,
      ),
    );
  }
}

/// A top bar for a Scaffold's appBar slot, zoomed by [TopBarZoom]. The Scaffold only uses the
/// preferred height as an upper bound, so it allows the largest zoom.
class ZoomedTopBar extends StatelessWidget implements PreferredSizeWidget {
  const ZoomedTopBar({super.key, required this.child});

  final PreferredSizeWidget child;

  @override
  Size get preferredSize => child.preferredSize * maxTopBarScale;

  @override
  Widget build(BuildContext context) => TopBarZoom(child: child);
}

/// The choices of the top bar size setting.
const double minTopBarScale = 1.0;
const double maxTopBarScale = 2.0;

/// The size of [box] on screen, with the zoom of the bars above it.
Size globalSize(RenderBox box) => MatrixUtils.transformRect(box.getTransformTo(null), Offset.zero & box.size).size;

class _Zoom extends SingleChildRenderObjectWidget {
  const _Zoom({required this.scale, super.child});

  final double scale;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderZoom(scale);

  @override
  void updateRenderObject(BuildContext context, _RenderZoom renderObject) => renderObject.scale = scale;
}

class _RenderZoom extends RenderProxyBox {
  _RenderZoom(this._scale);

  double _scale;
  set scale(double value) {
    if (value == _scale) return;
    _scale = value;
    markNeedsLayout();
  }

  Matrix4 get _transform => Matrix4.diagonal3Values(_scale, _scale, 1);

  @override
  void performLayout() {
    final c = constraints;
    if (child == null) {
      size = c.smallest;
      return;
    }
    child!.layout(
      BoxConstraints(
        minWidth: c.minWidth / _scale,
        maxWidth: c.maxWidth / _scale,
        minHeight: c.minHeight / _scale,
        maxHeight: c.maxHeight / _scale,
      ),
      parentUsesSize: true,
    );
    size = c.constrain(child!.size * _scale);
  }

  @override
  double computeMinIntrinsicWidth(double height) => (child?.getMinIntrinsicWidth(height / _scale) ?? 0) * _scale;
  @override
  double computeMaxIntrinsicWidth(double height) => (child?.getMaxIntrinsicWidth(height / _scale) ?? 0) * _scale;
  @override
  double computeMinIntrinsicHeight(double width) => (child?.getMinIntrinsicHeight(width / _scale) ?? 0) * _scale;
  @override
  double computeMaxIntrinsicHeight(double width) => (child?.getMaxIntrinsicHeight(width / _scale) ?? 0) * _scale;

  @override
  Size computeDryLayout(BoxConstraints c) {
    if (child == null) return c.smallest;
    final childSize = child!.getDryLayout(BoxConstraints(
      minWidth: c.minWidth / _scale,
      maxWidth: c.maxWidth / _scale,
      minHeight: c.minHeight / _scale,
      maxHeight: c.maxHeight / _scale,
    ));
    return c.constrain(childSize * _scale);
  }

  @override
  bool get alwaysNeedsCompositing => child != null;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) return;
    layer = context.pushTransform(
      needsCompositing,
      offset,
      _transform,
      (context, offset) => context.paintChild(child!, offset),
      oldLayer: layer is TransformLayer ? layer as TransformLayer : null,
    );
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    if (child == null) return false;
    return result.addWithPaintTransform(
      transform: _transform,
      position: position,
      hitTest: (result, position) => child!.hitTest(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) => transform.multiply(_transform);
}
