// Find me (FCP's docs/ENTERPRISE_CALLING.md §3.4, D8 finding 78): steps
// rung one after another once the user's own phones go unanswered, before
// the no-answer forward. Each step's people and numbers ring together; a
// step may ask whoever answers to press 1, so a mobile's voicemail does not
// take the call.

import 'package:flutter/material.dart';

import '../../l10n/app_localizations.dart';
import '../phone/phone_api.dart';

/// What a typed target is, or why it will not do (null: it will). The
/// user's own phones, someone in the directory by name, an extension, or a
/// number in international form; voicemail, flows and queues cannot be
/// rung by a step. As FCP's admin checks it.
({String? target, String? error}) parseFindMeTarget(
  String typed,
  List<Person> people,
  Strings s,
) {
  final text = typed.trim();
  if (text.isEmpty) return (target: null, error: s.findMeTypeSomething);
  final lower = text.toLowerCase();
  if (lower == 'devices') return (target: 'devices', error: null);
  for (final p in people) {
    if (p.name.toLowerCase() == lower && p.dial.isNotEmpty) {
      return (target: p.dial, error: null);
    }
  }
  if (lower == 'voicemail' ||
      lower.startsWith('flow:') ||
      lower.startsWith('queue:')) {
    return (target: null, error: s.findMeNotVoicemail);
  }
  final compact = text.replaceAll(RegExp(r'[\s().-]'), '');
  if (RegExp(r'^\+[1-9]\d{6,14}$').hasMatch(compact)) {
    return (target: compact, error: null);
  }
  if (RegExp(r'^\d{2,8}$').hasMatch(compact)) {
    return (target: compact, error: null);
  }
  if (RegExp(r'^\d+$').hasMatch(compact)) {
    return (target: null, error: s.findMeInternational);
  }
  if (lower.startsWith('sip:') || lower.startsWith('sips:')) {
    return (target: text, error: null);
  }
  return (target: null, error: s.findMeUnknown(text));
}

/// A target as it reads: the user's phones, a person by name, or itself.
String findMeTargetLabel(String target, List<Person> people, Strings s) {
  if (target == 'devices') return s.findMeMyPhones;
  final text = target.startsWith('number:')
      ? target.substring('number:'.length)
      : target.startsWith('ext:')
      ? target.substring('ext:'.length)
      : target;
  for (final p in people) {
    if (p.dial == text) return '${p.name} ($text)';
  }
  return text;
}

/// How the find-me reads in the settings list.
String findMeSummary(FindMe f, List<Person> people, Strings s) {
  final steps = f.steps.where((st) => st.targets.isNotEmpty).toList();
  if (!f.enabled || steps.isEmpty) return s.findMeOff;
  return [
    for (final st in steps)
      st.targets.map((t) => findMeTargetLabel(t, people, s)).join(' + '),
  ].join(' → ');
}

const _ringChoices = [10, 15, 20, 25, 30, 45, 60];

/// The find-me editor: what is kept when the user saves, or null.
class FindMeDialog extends StatefulWidget {
  const FindMeDialog({super.key, required this.current, required this.people});

  final FindMe current;
  final List<Person> people;

  @override
  State<FindMeDialog> createState() => _FindMeDialogState();
}

class _FindMeDialogState extends State<FindMeDialog> {
  late bool _enabled = widget.current.enabled;
  late List<FindMeStep> _steps = [...widget.current.steps];
  final Map<int, TextEditingController> _typed = {};
  final Map<int, String?> _errors = {};
  final List<TextEditingController> _retired = [];

  @override
  void initState() {
    super.initState();
    if (_enabled && _steps.isEmpty) _steps = [const FindMeStep()];
  }

  @override
  void dispose() {
    for (final c in [..._typed.values, ..._retired]) {
      c.dispose();
    }
    for (final f in _focus) {
      f.dispose();
    }
    super.dispose();
  }

  TextEditingController _field(int i) =>
      _typed.putIfAbsent(i, TextEditingController.new);

  // One focus node per step position, kept for the dialog's life.
  final List<FocusNode> _focus = [];
  FocusNode _focusOf(int i) {
    while (_focus.length <= i) {
      _focus.add(FocusNode());
    }
    return _focus[i];
  }

  void _set(int i, FindMeStep step) =>
      setState(() => _steps = [..._steps]..[i] = step);

  void _add(int i, String text, Strings s) {
    final parsed = parseFindMeTarget(text, widget.people, s);
    setState(() => _errors[i] = parsed.error);
    final target = parsed.target;
    if (target == null) return;
    if (!_steps[i].targets.contains(target)) {
      _set(i, _steps[i].copyWith(targets: [..._steps[i].targets, target]));
    }
    _field(i).clear();
  }

  void _move(int i, int by) {
    final j = i + by;
    if (j < 0 || j >= _steps.length) return;
    setState(() {
      final next = [..._steps];
      final t = next[i];
      next[i] = next[j];
      next[j] = t;
      _steps = next;
      // The fields follow their steps.
      final a = _typed.remove(i), b = _typed.remove(j);
      if (a != null) _typed[j] = a;
      if (b != null) _typed[i] = b;
      _errors.clear();
    });
  }

  void _remove(int i) => setState(() {
    _steps = [..._steps]..removeAt(i);
    // Disposed with the dialog: its field may still hold it this frame.
    if (_typed.remove(i) case final gone?) _retired.add(gone);
    // Fields after it move up one.
    final moved = {
      for (final e in _typed.entries) (e.key > i ? e.key - 1 : e.key): e.value,
    };
    _typed
      ..clear()
      ..addAll(moved);
    _errors.clear();
  });

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(s.findMe),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(s.findMeExplained, style: theme.textTheme.bodySmall),
            SwitchListTile(
              key: const Key('findMeOn'),
              contentPadding: EdgeInsets.zero,
              title: Text(s.findMeOn),
              value: _enabled,
              onChanged: (on) => setState(() {
                _enabled = on;
                if (on && _steps.isEmpty) _steps = [const FindMeStep()];
              }),
            ),
            if (_enabled) ...[
              for (var i = 0; i < _steps.length; i++)
                _StepCard(
                  key: Key('findMeStep-$i'),
                  index: i,
                  count: _steps.length,
                  step: _steps[i],
                  people: widget.people,
                  field: _field(i),
                  focus: _focusOf(i),
                  error: _errors[i],
                  onAdd: (text) => _add(i, text, s),
                  onChanged: (step) => _set(i, step),
                  onMove: (by) => _move(i, by),
                  onRemove: () => _remove(i),
                ),
              if (_steps.length < FindMe.maxSteps)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('findMeAddStep'),
                    icon: const Icon(Icons.add),
                    label: Text(s.findMeAddStep),
                    onPressed: () =>
                        setState(() => _steps = [..._steps, const FindMeStep()]),
                  ),
                ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
        ),
        FilledButton(
          key: const Key('findMeSave'),
          onPressed: () => Navigator.of(context).pop(
            FindMe(
              enabled: _enabled,
              // A step with no one to ring is left out.
              steps: _steps.where((st) => st.targets.isNotEmpty).toList(),
            ),
          ),
          child: Text(s.saveButton),
        ),
      ],
    );
  }
}

class _StepCard extends StatelessWidget {
  const _StepCard({
    super.key,
    required this.index,
    required this.count,
    required this.step,
    required this.people,
    required this.field,
    required this.focus,
    required this.error,
    required this.onAdd,
    required this.onChanged,
    required this.onMove,
    required this.onRemove,
  });

  final int index;
  final int count;
  final FindMeStep step;
  final List<Person> people;
  final TextEditingController field;
  final FocusNode focus;
  final String? error;
  final ValueChanged<String> onAdd;
  final ValueChanged<FindMeStep> onChanged;
  final ValueChanged<int> onMove;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final s = Strings.of(context);
    final theme = Theme.of(context);
    final choices = {..._ringChoices, step.ringSecs}.toList()..sort();
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 6),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(s.findMeStep(index + 1), style: theme.textTheme.titleSmall),
                const Spacer(),
                IconButton(
                  key: Key('findMeUp-$index'),
                  tooltip: s.findMeMoveUp,
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: index == 0 ? null : () => onMove(-1),
                ),
                IconButton(
                  key: Key('findMeDown-$index'),
                  tooltip: s.findMeMoveDown,
                  icon: const Icon(Icons.arrow_downward),
                  onPressed: index == count - 1 ? null : () => onMove(1),
                ),
                IconButton(
                  key: Key('findMeRemove-$index'),
                  tooltip: s.findMeRemoveStep,
                  icon: const Icon(Icons.delete_outline),
                  onPressed: onRemove,
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                if (step.targets.isEmpty)
                  Text(
                    s.findMeEmptyStep,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                for (final t in step.targets)
                  InputChip(
                    key: Key('findMeTarget-$index-$t'),
                    avatar: Icon(
                      t == 'devices' ? Icons.devices : Icons.phone,
                      size: 16,
                    ),
                    label: Text(findMeTargetLabel(t, people, s)),
                    onDeleted: () => onChanged(
                      step.copyWith(
                        targets: step.targets.where((x) => x != t).toList(),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: RawAutocomplete<Person>(
                    textEditingController: field,
                    focusNode: focus,
                    optionsBuilder: (value) {
                      final q = value.text.trim().toLowerCase();
                      if (q.isEmpty) return const Iterable<Person>.empty();
                      return people
                          .where(
                            (p) =>
                                p.dial.isNotEmpty &&
                                (p.name.toLowerCase().contains(q) ||
                                    p.dial.startsWith(q)),
                          )
                          .take(8);
                    },
                    displayStringForOption: (p) => p.name,
                    onSelected: (p) => onAdd(p.name),
                    optionsViewBuilder: (context, select, options) => Align(
                      alignment: Alignment.topLeft,
                      child: Material(
                        elevation: 4,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(
                            maxHeight: 240,
                            maxWidth: 360,
                          ),
                          child: ListView(
                            padding: EdgeInsets.zero,
                            shrinkWrap: true,
                            children: [
                              for (final p in options)
                                ListTile(
                                  dense: true,
                                  title: Text(p.name),
                                  subtitle: Text(p.dial),
                                  onTap: () => select(p),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    fieldViewBuilder: (context, controller, focus, submit) =>
                        TextField(
                          key: Key('findMeAdd-$index'),
                          controller: controller,
                          focusNode: focus,
                          decoration: InputDecoration(
                            labelText: s.findMeAddTarget,
                            errorText: error,
                            errorMaxLines: 3,
                          ),
                          onSubmitted: (text) => onAdd(text),
                        ),
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: IconButton.filledTonal(
                    key: Key('findMeAddButton-$index'),
                    tooltip: s.findMeAddTarget,
                    icon: const Icon(Icons.add),
                    onPressed: () => onAdd(field.text),
                  ),
                ),
              ],
            ),
            if (!step.targets.contains('devices'))
              TextButton.icon(
                key: Key('findMeMyPhones-$index'),
                icon: const Icon(Icons.devices),
                label: Text(s.findMeMyPhones),
                onPressed: () => onAdd('devices'),
              ),
            Row(
              children: [
                Text(s.findMeRingFor),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  key: Key('findMeSecs-$index'),
                  value: step.ringSecs,
                  items: [
                    for (final secs in choices)
                      DropdownMenuItem(
                        key: Key('findMeSecs-$index-$secs'),
                        value: secs,
                        child: Text(s.findMeSeconds(secs)),
                      ),
                  ],
                  onChanged: (secs) =>
                      onChanged(step.copyWith(ringSecs: secs ?? step.ringSecs)),
                ),
              ],
            ),
            SwitchListTile(
              key: Key('findMeConfirm-$index'),
              contentPadding: EdgeInsets.zero,
              title: Text(s.findMeConfirm),
              subtitle: Text(s.findMeConfirmSubtitle),
              value: step.confirm,
              onChanged: (on) => onChanged(step.copyWith(confirm: on)),
            ),
          ],
        ),
      ),
    );
  }
}
