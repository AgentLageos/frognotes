import 'package:flutter/material.dart';

import 'package:frognotes/features/editor/figures/figure_kinds.dart';
import 'package:frognotes/features/editor/models/tools/tool.dart';
import '../../../../l10n/app_localizations.dart';

/// An entry of the diagram menu: a figure kind with preset parameters, placed on the page
/// ([ownPage] false) or on a new page of its own after the current one.
class DiagramTemplate {
  final String id;
  final String kind;
  final String Function(AppLocalizations l) label;
  final bool ownPage;

  /// Size when placed on a page (mm); own-page diagrams fill their page.
  final Size size;

  /// Parameters that differ from the kind's defaults.
  final Map<String, dynamic> preset;

  const DiagramTemplate({
    required this.id,
    required this.kind,
    required this.label,
    this.ownPage = false,
    this.size = const Size(80, 60),
    this.preset = const {},
  });

  FigureKind get figureKind => FigureKinds.byID(kind)!;

  static const List<DiagramTemplate> all = [
    DiagramTemplate(id: 'axes', kind: 'axes', label: _axes, size: Size(80, 60)),
    DiagramTemplate(id: 'semilog', kind: 'semilog', label: _semilog, size: Size(110, 60)),
    DiagramTemplate(id: 'loglog', kind: 'loglog', label: _loglog, size: Size(100, 80)),
    DiagramTemplate(id: 'bode', kind: 'bode', label: _bode, size: Size(110, 90)),
    DiagramTemplate(id: 'polar', kind: 'polar', label: _polar, size: Size(70, 70)),
    DiagramTemplate(id: 'complexPlane', kind: 'complexPlane', label: _complexPlane, size: Size(70, 70)),
    DiagramTemplate(id: 'numberLine', kind: 'numberLine', label: _numberLine, size: Size(110, 12)),
    DiagramTemplate(id: 'smith', kind: 'smith', label: _smith, ownPage: true),
    DiagramTemplate(id: 'smithInverted', kind: 'smith', label: _smithInverted, ownPage: true, preset: {'inverted': true}),
    DiagramTemplate(id: 'semilogPage', kind: 'semilog', label: _semilog, ownPage: true, preset: {'xDecades': 4, 'yMax': 20.0}),
    DiagramTemplate(id: 'loglogPage', kind: 'loglog', label: _loglog, ownPage: true, preset: {'xDecades': 3, 'yDecades': 4}),
    DiagramTemplate(id: 'polarPage', kind: 'polar', label: _polar, ownPage: true, preset: {'rings': 10}),
  ];

  static DiagramTemplate? byID(String id) {
    for (final t in all) {
      if (t.id == id) return t;
    }
    return null;
  }

  static String _axes(AppLocalizations l) => l.diagram_axes;
  static String _semilog(AppLocalizations l) => l.diagram_semilog;
  static String _loglog(AppLocalizations l) => l.diagram_loglog;
  static String _bode(AppLocalizations l) => l.diagram_bode;
  static String _polar(AppLocalizations l) => l.diagram_polar;
  static String _complexPlane(AppLocalizations l) => l.diagram_complex_plane;
  static String _numberLine(AppLocalizations l) => l.diagram_number_line;
  static String _smith(AppLocalizations l) => l.diagram_smith;
  static String _smithInverted(AppLocalizations l) => l.diagram_smith_inverted;
}

/// Diagram tool: a menu on the left lists the diagrams; a tap on the page places the chosen one
/// there (at its default size), or selects a diagram tapped, to move, scale, recolour, edit or
/// remove it. Diagrams that need a page of their own are inserted as a new page from the menu.
///
/// Each diagram's parameters start from [defaults] (set in the menu, saved with the toolbar).
class DiagramTool extends Tool {
  /// The [DiagramTemplate.id] placed by a tap.
  String template;

  /// Parameters per template that differ from its preset.
  Map<String, Map<String, dynamic>> defaults;

  DiagramTool({String? template, Map<String, Map<String, dynamic>>? defaults, super.finger, super.toolID})
      : template = template ?? 'axes',
        defaults = defaults ?? {};

  DiagramTool copyWith({String? template, Map<String, Map<String, dynamic>>? defaults, bool? finger, int? toolID}) => DiagramTool(
        template: template ?? this.template,
        defaults: defaults ?? this.defaults,
        finger: finger ?? this.finger,
        toolID: toolID ?? this.toolID,
      );

  /// Parameters of a new diagram from [template]: the kind's, the template's, then the user's.
  Map<String, dynamic> paramsFor(DiagramTemplate template) => {
        ...template.figureKind.defaultParams,
        ...template.preset,
        ...?defaults[template.id],
      };

  /// This tool with [params] as the defaults of [template].
  DiagramTool withDefaults(DiagramTemplate template, Map<String, dynamic> params) =>
      copyWith(defaults: {...defaults, template.id: Map.of(params)});

  /// This tool without user defaults for [template].
  DiagramTool withoutDefaults(DiagramTemplate template) => copyWith(defaults: {...defaults}..remove(template.id));

  @override
  Map<String, dynamic> toJson() => {
        'type': type,
        'template': template,
        'defaults': defaults,
        'finger': finger,
      };

  factory DiagramTool.fromJson(Map<String, dynamic> json) {
    final defaults = <String, Map<String, dynamic>>{};
    final raw = json['defaults'];
    if (raw is Map) {
      for (final entry in raw.entries) {
        if (entry.value is Map) defaults[entry.key as String] = Map<String, dynamic>.from(entry.value as Map);
      }
    }
    final template = json['template'] as String?;
    return DiagramTool(
      template: template != null && DiagramTemplate.byID(template) != null ? template : null,
      defaults: defaults,
      finger: json['finger'] as bool?,
    );
  }

  @override
  String get type => 'DiagramTool';
}
