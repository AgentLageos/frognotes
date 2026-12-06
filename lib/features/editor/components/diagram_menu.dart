import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frognotes/core/providers/global_providers.dart';
import 'package:frognotes/features/editor/figures/figure_kinds.dart';
import 'package:frognotes/features/editor/models/page/figure_model.dart';
import 'package:frognotes/features/editor/models/tools/diagram_tool.dart';
import '../../../l10n/app_localizations.dart';

/// The diagram tool's menu, over the left side of the editor while the tool is selected: the
/// diagrams for the page (a tap chooses the one a tap on the page places) and those with a page of
/// their own (a tap inserts that page via [onInsertPage]). The tune button of an entry sets its
/// defaults.
class DiagramMenu extends ConsumerStatefulWidget {
  const DiagramMenu({super.key, required this.onInsertPage, this.editorIndex = 0});

  final void Function(DiagramTemplate template, DiagramTool tool) onInsertPage;
  final int editorIndex;

  @override
  ConsumerState<DiagramMenu> createState() => _DiagramMenuState();
}

class _DiagramMenuState extends ConsumerState<DiagramMenu> {
  bool _collapsed = false;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    final setup = ref.watch(editorSetupProvider)[widget.editorIndex];
    final toolIndex = setup.toolIndex;
    final tool = setup.tools[toolIndex];
    if (tool is! DiagramTool) return const SizedBox.shrink();
    final theme = Theme.of(context);

    if (_collapsed) {
      return Material(
        elevation: 4,
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.horizontal(right: Radius.circular(12)),
        child: IconButton(
          tooltip: l.diagram_menu_title,
          icon: const Icon(Icons.chevron_right),
          onPressed: () => setState(() => _collapsed = false),
        ),
      );
    }

    Widget entry(DiagramTemplate template) {
      final selected = !template.ownPage && tool.template == template.id;
      return ListTile(
        dense: true,
        selected: selected,
        selectedTileColor: theme.colorScheme.primary.withValues(alpha: 0.12),
        contentPadding: const EdgeInsets.only(left: 8, right: 0),
        leading: SizedBox(width: 44, height: 34, child: CustomPaint(painter: _PreviewPainter(template, theme.colorScheme.onSurface))),
        title: Text(template.label(l)),
        trailing: template.figureKind.params.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.tune, size: 20),
                tooltip: l.diagram_defaults(template.label(l)),
                onPressed: () => _editDefaults(template, toolIndex),
              ),
        onTap: () {
          if (template.ownPage) {
            widget.onInsertPage(template, tool);
          } else {
            ref.read(editorSetupProvider.notifier).setTool(widget.editorIndex, toolIndex, tool.copyWith(template: template.id));
          }
        },
      );
    }

    Widget header(String text, {Widget? trailing}) => Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 4, 2),
          child: Row(children: [
            Expanded(child: Text(text, style: theme.textTheme.labelLarge?.copyWith(color: theme.colorScheme.primary))),
            ?trailing,
          ]),
        );

    return Material(
      elevation: 4,
      color: theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 260,
        child: ListView(
          padding: const EdgeInsets.only(bottom: 8),
          shrinkWrap: true,
          children: [
            header(l.diagram_on_page,
                trailing: IconButton(
                  icon: const Icon(Icons.chevron_left),
                  visualDensity: VisualDensity.compact,
                  onPressed: () => setState(() => _collapsed = true),
                )),
            for (final t in DiagramTemplate.all)
              if (!t.ownPage) entry(t),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 4),
              child: Text(l.diagram_place_hint, style: theme.textTheme.bodySmall),
            ),
            const Divider(),
            header(l.diagram_own_page),
            for (final t in DiagramTemplate.all)
              if (t.ownPage) entry(t),
          ],
        ),
      ),
    );
  }

  Future<void> _editDefaults(DiagramTemplate template, int toolIndex) async {
    final l = AppLocalizations.of(context)!;
    final tool = ref.read(editorSetupProvider)[widget.editorIndex].tools[toolIndex];
    if (tool is! DiagramTool) return;
    final result = await showFigureParamsDialog(context, template.figureKind, tool.paramsFor(template),
        title: l.diagram_defaults(template.label(l)), resetTo: {...template.figureKind.defaultParams, ...template.preset});
    if (result == null || !mounted) return;
    final current = ref.read(editorSetupProvider)[widget.editorIndex].tools[toolIndex];
    if (current is! DiagramTool) return;
    ref.read(editorSetupProvider.notifier).setTool(widget.editorIndex, toolIndex, current.withDefaults(template, result));
  }
}

/// A small picture of a template's diagram (without labels).
class _PreviewPainter extends CustomPainter {
  _PreviewPainter(this.template, this.color);

  final DiagramTemplate template;
  final Color color;

  static final Map<String, FigureModel> _figures = {};

  @override
  void paint(Canvas canvas, Size size) {
    final figureSize = template.ownPage ? (template.figureKind.aspect != null ? const Size(100, 100) : const Size(100, 140)) : template.size;
    final figure = _figures[template.id] ??= FigureModel(
      kind: template.kind,
      position: Offset.zero,
      width: figureSize.width,
      height: figureSize.height,
      params: {...template.figureKind.defaultParams, ...template.preset, 'labels': false, 'scales': false},
    );
    final scale = math.min(size.width / figure.width, size.height / figure.height);
    canvas.save();
    canvas.translate((size.width - figure.width * scale) / 2, (size.height - figure.height * scale) / 2);
    canvas.scale(scale);
    // lines a little stronger than on the page, so they show at this size
    final drawing = figure.drawing;
    for (final line in drawing.lines) {
      if (line.points.length < 2) continue;
      canvas.drawPath(
        Path()..addPolygon(line.points, false),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = (line.weight == FigureLineWeight.axis ? 1.2 : 0.6) / scale
          ..color = color.withValues(alpha: line.weight == FigureLineWeight.minor ? 0.35 : 0.9),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_PreviewPainter oldDelegate) => oldDelegate.template != template || oldDelegate.color != color;
}

/// Asks for the parameters of a figure of [kind], starting from [params]. Returns the changed
/// parameters (all of [params] plus the edited ones), or null if cancelled. With [resetTo], a
/// reset button fills in those values.
Future<Map<String, dynamic>?> showFigureParamsDialog(BuildContext context, FigureKind kind, Map<String, dynamic> params,
    {String? title, Map<String, dynamic>? resetTo}) {
  return showDialog<Map<String, dynamic>>(
    context: context,
    builder: (context) => _FigureParamsDialog(kind: kind, params: params, title: title, resetTo: resetTo),
  );
}

class _FigureParamsDialog extends StatefulWidget {
  const _FigureParamsDialog({required this.kind, required this.params, this.title, this.resetTo});

  final FigureKind kind;
  final Map<String, dynamic> params;
  final String? title;
  final Map<String, dynamic>? resetTo;

  @override
  State<_FigureParamsDialog> createState() => _FigureParamsDialogState();
}

class _FigureParamsDialogState extends State<_FigureParamsDialog> {
  final Map<String, TextEditingController> _fields = {};
  final Map<String, bool> _toggles = {};
  final Map<String, String?> _errors = {};

  @override
  void initState() {
    super.initState();
    _fill({...widget.kind.defaultParams, ...widget.params});
  }

  void _fill(Map<String, dynamic> values) {
    for (final param in widget.kind.params) {
      final value = values[param.key];
      switch (param.type) {
        case FigureParamType.toggle:
          _toggles[param.key] = value is bool ? value : false;
        case FigureParamType.number:
        case FigureParamType.integer:
          final text = value is num
              ? (param.type == FigureParamType.integer ? value.round().toString() : formatFigureNumber(value.toDouble()))
              : '';
          (_fields[param.key] ??= TextEditingController()).text = text;
      }
    }
    _errors.clear();
  }

  @override
  void dispose() {
    for (final c in _fields.values) {
      c.dispose();
    }
    super.dispose();
  }

  /// The values entered, or null (with [_errors] set) if one isn't a number in its range.
  Map<String, dynamic>? _result(AppLocalizations l) {
    final result = {...widget.params};
    _errors.clear();
    for (final param in widget.kind.params) {
      if (param.type == FigureParamType.toggle) {
        result[param.key] = _toggles[param.key] ?? false;
        continue;
      }
      final text = _fields[param.key]!.text.trim().replaceAll(',', '.');
      final value = double.tryParse(text);
      final min = param.min, max = param.max;
      if (value == null || !value.isFinite || (min != null && value < min) || (max != null && value > max)) {
        _errors[param.key] = min != null && max != null
            ? '${formatFigureNumber(min)} … ${formatFigureNumber(max)}'
            : min != null
                ? '≥ ${formatFigureNumber(min)}'
                : l.figure_invalid;
        continue;
      }
      result[param.key] = param.type == FigureParamType.integer ? value.round() : value;
    }
    return _errors.isEmpty ? result : null;
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context)!;
    return AlertDialog(
      title: Text(widget.title ?? l.diagram_edit),
      content: SizedBox(
        width: 360,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final param in widget.kind.params)
                if (param.type == FigureParamType.toggle)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(param.label(l)),
                    value: _toggles[param.key] ?? false,
                    onChanged: (v) => setState(() => _toggles[param.key] = v),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: TextField(
                      controller: _fields[param.key],
                      decoration: InputDecoration(labelText: param.label(l), errorText: _errors[param.key], isDense: true),
                      keyboardType: TextInputType.numberWithOptions(signed: true, decimal: param.type == FigureParamType.number),
                      inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.,\-]'))],
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: [
        if (widget.resetTo case final reset?)
          TextButton(onPressed: () => setState(() => _fill(reset)), child: Text(l.diagram_reset)),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: Text(l.cancel)),
        FilledButton(
          onPressed: () {
            final result = _result(l);
            if (result == null) {
              setState(() {});
              return;
            }
            Navigator.of(context).pop(result);
          },
          child: Text(l.ok),
        ),
      ],
    );
  }
}
