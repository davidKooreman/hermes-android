// The avatar picker: choose an agent's god and the colour it is drawn in.
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../nextgen/nextgen_preferences.dart';
import '../../nextgen/theme/nextgen_theme.dart';
import '../l10n/l10n.dart';
import 'pantheon.dart';

/// What the picker returns: the look, and whether to also store it as a
/// picture so apps that do not know Pantheon avatars show the same face.
typedef PantheonChoice = ({PantheonLook look, bool publish});

/// Opens the picker for the agent called [name]. Null when it was closed
/// without saving.
Future<PantheonChoice?> showPantheonPicker(
  BuildContext context, {
  required String name,
  required String title,
  required PantheonLook initial,
  bool publish = true,
}) => showModalBottomSheet<PantheonChoice>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => PantheonPickerSheet(
    name: name,
    title: title,
    initial: initial,
    publish: publish,
  ),
);

class PantheonPickerSheet extends StatefulWidget {
  const PantheonPickerSheet({
    super.key,
    required this.name,
    required this.title,
    required this.initial,
    this.publish = true,
  });

  final String name;
  final String title;
  final PantheonLook initial;
  final bool publish;

  @override
  State<PantheonPickerSheet> createState() => _PantheonPickerSheetState();
}

class _PantheonPickerSheetState extends State<PantheonPickerSheet> {
  late String _god = widget.initial.god;
  late String _tone = widget.initial.tone;
  late bool _publish = widget.publish;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final god = pantheonGod(_god) ?? pantheonGods.first;
    final suggested = suggestPantheonGod(widget.title)?.id;
    return FractionallySizedBox(
      heightFactor: .92,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NgType.heading.copyWith(color: c.text),
                  ),
                ),
                IconButton(
                  tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ],
            ),
          ),
          Expanded(
            // Not a lazy list: it is short, and every control must exist for
            // keyboard and screen-reader users to reach it.
            child: SingleChildScrollView(
              key: const ValueKey('pantheon-picker-list'),
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      PantheonMedallion(
                        key: const ValueKey('pantheon-preview'),
                        god: god,
                        tone: _tone,
                        size: 96,
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              god.name,
                              style: NgType.heading.copyWith(color: c.text),
                            ),
                            if (widget.title.trim().isNotEmpty)
                              Text(
                                widget.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: NgType.bodySmall.copyWith(
                                  color: c.text2,
                                ),
                              ),
                            const SizedBox(height: 8),
                            // The same face at the sizes the app uses.
                            Row(
                              children: [
                                for (final size in const [40.0, 28.0])
                                  Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: PantheonMedallion(
                                      god: god,
                                      tone: _tone,
                                      size: size,
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  LayoutBuilder(
                    builder: (context, constraints) {
                      const gap = 8.0;
                      final columns = (constraints.maxWidth / 92).floor().clamp(
                        3,
                        7,
                      );
                      final width =
                          (constraints.maxWidth - gap * (columns - 1)) /
                          columns;
                      return Wrap(
                        spacing: gap,
                        runSpacing: gap,
                        children: [
                          for (final option in pantheonGods)
                            _GodTile(
                              god: option,
                              tone: _tone,
                              width: width,
                              selected: option.id == _god,
                              suggested: option.id == suggested,
                              onTap: () => setState(() => _god = option.id),
                            ),
                        ],
                      );
                    },
                  ),
                  const SizedBox(height: 18),
                  Text(
                    context.sharedL10n.ng_bots_avatar_colour,
                    style: NgType.label.copyWith(color: c.text2),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      for (final tone in pantheonTones)
                        _ToneChip(
                          tone: tone,
                          selected: tone == _tone,
                          onTap: () => setState(() => _tone = tone),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  SwitchListTile(
                    key: const ValueKey('pantheon-publish'),
                    contentPadding: EdgeInsets.zero,
                    title: Text(context.sharedL10n.ng_pantheon_publish),
                    value: _publish,
                    onChanged: (value) => setState(() => _publish = value),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: const ValueKey('pantheon-save'),
                onPressed: () => Navigator.of(context).pop((
                  look: PantheonLook(god: _god, tone: _tone),
                  publish: _publish,
                )),
                child: Text(context.sharedL10n.ng_save),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _GodTile extends StatelessWidget {
  const _GodTile({
    required this.god,
    required this.tone,
    required this.width,
    required this.selected,
    required this.suggested,
    required this.onTap,
  });

  final PantheonGod god;
  final String tone;
  final double width;
  final bool selected;
  final bool suggested;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    return Semantics(
      button: true,
      selected: selected,
      label: god.name,
      child: InkWell(
        key: ValueKey('pantheon-god-${god.id}'),
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            width: width,
            padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
            decoration: BoxDecoration(
              color: selected ? c.accentSoft : null,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: selected ? c.accent : c.stroke),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                PantheonMedallion(god: god, tone: tone, size: 44),
                const SizedBox(height: 6),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    god.name,
                    maxLines: 1,
                    style: NgType.caption.copyWith(color: c.text),
                  ),
                ),
                // The line is always there so every tile is the same height.
                Opacity(
                  opacity: suggested ? 1 : 0,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      context.sharedL10n.ng_pantheon_suggested,
                      maxLines: 1,
                      style: NgType.caption.copyWith(
                        color: c.accentText,
                        fontSize: 10,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ToneChip extends StatelessWidget {
  const _ToneChip({
    required this.tone,
    required this.selected,
    required this.onTap,
  });

  final String tone;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final fill = pantheonColors(context, tone).fill;
    final label = switch (tone) {
      pantheonToneTheme => context.sharedL10n.ng_pantheon_tone_theme,
      pantheonToneMono => context.sharedL10n.ng_pantheon_tone_mono,
      _ => null,
    };
    final dot = Container(
      width: 18,
      height: 18,
      decoration: BoxDecoration(
        color: fill,
        shape: BoxShape.circle,
        border: Border.all(color: c.strokeStrong),
      ),
    );
    return Semantics(
      button: true,
      selected: selected,
      label: label ?? tone,
      child: InkWell(
        key: ValueKey('pantheon-tone-$tone'),
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: ExcludeSemantics(
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: label == null ? 8 : 12,
              vertical: 8,
            ),
            decoration: BoxDecoration(
              color: selected ? c.accentSoft : null,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: selected ? c.accent : c.stroke),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                dot,
                if (label != null) ...[
                  const SizedBox(width: 8),
                  // Shrinks before it overflows at large text sizes.
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: NgType.label.copyWith(color: c.text),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The god grid and the colour choices, for a form that picks an avatar
/// in place (the New agent form) instead of in the picker sheet.
class PantheonField extends StatelessWidget {
  const PantheonField({
    super.key,
    required this.look,
    required this.onChanged,
    this.title = '',
  });

  final PantheonLook look;
  final ValueChanged<PantheonLook> onChanged;

  /// The agent's title so far: the god it suggests is tagged.
  final String title;

  @override
  Widget build(BuildContext context) {
    final c = NgColors.of(context);
    final god = pantheonGod(look.god) ?? pantheonGods.first;
    final suggested = suggestPantheonGod(title)?.id;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            PantheonMedallion(
              key: const ValueKey('pantheon-field-preview'),
              god: god,
              tone: look.tone,
              size: 64,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                god.name,
                style: NgType.heading.copyWith(color: c.text),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 8.0;
            final columns = (constraints.maxWidth / 92).floor().clamp(3, 7);
            final width =
                (constraints.maxWidth - gap * (columns - 1)) / columns;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                for (final option in pantheonGods)
                  _GodTile(
                    god: option,
                    tone: look.tone,
                    width: width,
                    selected: option.id == look.god,
                    suggested: option.id == suggested,
                    onTap: () => onChanged(
                      PantheonLook(god: option.id, tone: look.tone),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 14),
        Text(
          context.sharedL10n.ng_bots_avatar_colour,
          style: NgType.label.copyWith(color: c.text2),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final tone in pantheonTones)
              _ToneChip(
                tone: tone,
                selected: tone == look.tone,
                onTap: () => onChanged(PantheonLook(god: look.god, tone: tone)),
              ),
          ],
        ),
      ],
    );
  }
}

/// The medallion as a square PNG data URL, for apps that only show pictures.
/// A "theme" tone is drawn in [accent], the accent of the device saving it.
Future<({String dataUrl, Uint8List bytes})> renderPantheonPng(
  PantheonLook look, {
  required Brightness brightness,
  required NgAccent accent,
  int size = 512,
}) async {
  final god = pantheonGod(look.god) ?? pantheonGods.first;
  final c = NgColors.build(brightness, accent, false, true);
  var fill = c.accent, ink = c.onAccent;
  if (look.tone == pantheonToneMono) {
    fill = c.text;
    ink = c.background;
  } else {
    for (final fixed in NgAccent.values) {
      if (fixed.name == look.tone) {
        final colors = NgColors.build(brightness, fixed, false, true);
        fill = colors.accent;
        ink = colors.onAccent;
      }
    }
  }
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  final extent = size.toDouble();
  PantheonPainter(
    god: god,
    fill: fill,
    ink: ink,
  ).paint(canvas, Size(extent, extent));
  final image = await recorder.endRecording().toImage(size, size);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  final bytes = data!.buffer.asUint8List();
  return (
    dataUrl: 'data:image/png;base64,${base64Encode(bytes)}',
    bytes: bytes,
  );
}
