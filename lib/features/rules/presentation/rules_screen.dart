import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart';
import '../../../core/money/money.dart';
import '../../../core/providers.dart';
import '../../../core/theme/ploutos_theme.dart';
import '../../../core/widgets/category_icon.dart';
import '../../../core/widgets/common.dart';
import '../../transactions/presentation/category_picker.dart';
import '../data/rules_repository.dart';

const _fields = {'payee': 'Payee', 'description': 'Description'};
const _operators = {'contains': 'contains', 'starts_with': 'starts with', 'equals': 'is exactly'};

String describeRule(CategoryRule r, String currency) {
  final buf = StringBuffer('${_fields[r.field] ?? r.field} ${_operators[r.operator] ?? r.operator} "${r.pattern}"');
  String fmt(int minor) => Money(minor, currency).format();
  if (r.minAmountMinor != null && r.maxAmountMinor != null) {
    buf.write(', ${fmt(r.minAmountMinor!)}–${fmt(r.maxAmountMinor!)}');
  } else if (r.minAmountMinor != null) {
    buf.write(', at least ${fmt(r.minAmountMinor!)}');
  } else if (r.maxAmountMinor != null) {
    buf.write(', at most ${fmt(r.maxAmountMinor!)}');
  }
  return buf.toString();
}

final rulesProvider = StreamProvider((ref) => ref.watch(rulesRepositoryProvider).watchRules());

/// Categorisation rules: IF payee/description matches THEN category.
/// The first matching rule wins; rules run before any bank or AI category.
class RulesScreen extends ConsumerWidget {
  const RulesScreen({super.key});

  Future<void> _apply(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final n = await ref.read(rulesRepositoryProvider).applyToUncategorized();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          n == 0 ? 'No uncategorised transactions matched' : 'Categorised $n transaction${n == 1 ? '' : 's'}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rules = ref.watch(rulesProvider).value ?? const <RuleView>[];
    final currency = ref.watch(baseCurrencyProvider);
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: PloutosColors.mutedInk);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Rules'),
        actions: [
          if (rules.isNotEmpty)
            IconButton(
              tooltip: 'Apply to uncategorised',
              icon: const Icon(Icons.playlist_add_check),
              onPressed: () => _apply(context, ref),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => showRuleEditor(context),
        icon: const Icon(Icons.add),
        label: const Text('New rule'),
      ),
      body: rules.isEmpty
          ? const EmptyState(
              icon: Icons.rule,
              title: 'No rules yet',
              message:
                  'Rules categorise transactions automatically, for example payee contains "Netflix" → Subscriptions. '
                  'They run on every import and sync, before bank or AI suggestions.',
            )
          : ReorderableListView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
              header: Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
                child: Text('The first matching rule wins. Drag to reorder.', style: muted),
              ),
              onReorderItem: (from, to) {
                final ids = [for (final r in rules) r.rule.id];
                ids.insert(to, ids.removeAt(from));
                ref.read(rulesRepositoryProvider).reorder(ids);
              },
              children: [
                for (final r in rules)
                  Card(
                    key: ValueKey(r.rule.id),
                    child: ListTile(
                      leading: Icon(categoryIcon(r.category.iconKey), color: PloutosColors.gold),
                      title: Text(r.category.name),
                      subtitle: Text(describeRule(r.rule, currency)),
                      trailing: Switch(
                        value: r.rule.isEnabled,
                        onChanged: (v) => ref.read(rulesRepositoryProvider).setEnabled(r.rule.id, v),
                      ),
                      onTap: () => showRuleEditor(context, rule: r.rule),
                    ),
                  ),
              ],
            ),
    );
  }
}

/// Opens the rule editor; pass [rule] to edit, or [payee]/[categoryId] to
/// prefill a new rule (e.g. from a transaction the user just categorised).
Future<void> showRuleEditor(BuildContext context, {CategoryRule? rule, String? payee, String? categoryId}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _RuleEditor(rule: rule, payee: payee, categoryId: categoryId),
    );

class _RuleEditor extends ConsumerStatefulWidget {
  const _RuleEditor({this.rule, this.payee, this.categoryId});
  final CategoryRule? rule;
  final String? payee;
  final String? categoryId;

  @override
  ConsumerState<_RuleEditor> createState() => _RuleEditorState();
}

class _RuleEditorState extends ConsumerState<_RuleEditor> {
  late String _field = widget.rule?.field ?? 'payee';
  late String _operator = widget.rule?.operator ?? 'contains';
  late final _pattern = TextEditingController(text: widget.rule?.pattern ?? widget.payee ?? '');
  late String? _categoryId = widget.rule?.categoryId ?? widget.categoryId;
  late final TextEditingController _min;
  late final TextEditingController _max;
  var _applyExisting = true;
  Future<({int all, int uncategorized})>? _matches;

  String get _currency => ref.read(baseCurrencyProvider);

  @override
  void initState() {
    super.initState();
    String text(int? minor) {
      if (minor == null) return '';
      final digits = Money.minorUnitDigits(_currency);
      if (digits == 0) return '$minor';
      final s = minor.toString().padLeft(digits + 1, '0');
      return '${s.substring(0, s.length - digits)}.${s.substring(s.length - digits)}';
    }

    _min = TextEditingController(text: text(widget.rule?.minAmountMinor));
    _max = TextEditingController(text: text(widget.rule?.maxAmountMinor));
    // Schedule _refresh after the first frame to avoid async setState in initState
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    _pattern.dispose();
    _min.dispose();
    _max.dispose();
    super.dispose();
  }

  /// null = empty, otherwise the parsed absolute amount; throws on bad text.
  int? _amount(TextEditingController c) {
    if (c.text.trim().isEmpty) return null;
    final m = Money.tryParse(c.text, _currency);
    if (m == null) throw const FormatException();
    return m.minor.abs();
  }

  /// The rule as typed, with [categoryId]; null if incomplete or invalid.
  RuleDraft? _build(String? categoryId) {
    if (categoryId == null) return null;
    try {
      final d = RuleDraft(
        field: _field,
        operator: _operator,
        pattern: _pattern.text,
        categoryId: categoryId,
        minAmountMinor: _amount(_min),
        maxAmountMinor: _amount(_max),
      );
      return d.isValid ? d : null;
    } on FormatException {
      return null;
    }
  }

  RuleDraft? get _draft => _build(_categoryId);

  /// Match counts do not depend on the category, so show them before one is chosen.
  void _refresh() async {
    final d = _build(_categoryId ?? '');
    if (d == null) {
      if (mounted)
        setState(() {
          _matches = null;
        });
      return;
    }
    final m = await ref.read(rulesRepositoryProvider).countMatches(d);
    if (mounted)
      setState(() {
        _matches = Future.value(m);
      });
  }

  Future<void> _save() async {
    final d = _draft;
    if (d == null) return;
    final repo = ref.read(rulesRepositoryProvider);
    final messenger = ScaffoldMessenger.of(context);
    final navigator = Navigator.of(context);
    await repo.save(d, id: widget.rule?.id);
    final n = _applyExisting ? await repo.applyToUncategorized() : 0;
    navigator.pop();
    messenger.showSnackBar(
      SnackBar(content: Text(n > 0 ? 'Rule saved · categorised $n transaction${n == 1 ? '' : 's'}' : 'Rule saved')),
    );
  }

  Future<void> _delete() async {
    final navigator = Navigator.of(context);
    await ref.read(rulesRepositoryProvider).delete(widget.rule!.id);
    navigator.pop();
  }

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(categoriesProvider).value ?? const [];
    final category = [for (final g in groups) ...g.categories].where((c) => c.id == _categoryId).firstOrNull;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: PloutosColors.mutedInk);
    final draft = _draft;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.rule == null ? 'New rule' : 'Edit rule', style: Theme.of(context).textTheme.headlineSmall),
            const SizedBox(height: 16),
            Text('If', style: muted),
            const SizedBox(height: 8),
            SegmentedButton<String>(
              segments: [for (final e in _fields.entries) ButtonSegment(value: e.key, label: Text(e.value))],
              selected: {_field},
              onSelectionChanged: (s) {
                _field = s.first;
                _refresh();
              },
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: PopupMenuButton<String>(
                    initialValue: _operator,
                    onSelected: (v) {
                      _operator = v;
                      _refresh();
                    },
                    itemBuilder: (_) => [
                      for (final e in _operators.entries) PopupMenuItem(value: e.key, child: Text(e.value)),
                    ],
                    child: InputDecorator(
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'Operator',
                        border: OutlineInputBorder(),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: Text(_operators[_operator] ?? _operator, overflow: TextOverflow.ellipsis)),
                          const Icon(Icons.arrow_drop_down),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _pattern,
                    decoration: const InputDecoration(hintText: 'e.g. netflix', isDense: true),
                    onChanged: (_) => _refresh(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _min,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Min amount', hintText: 'Any', isDense: true),
                    onChanged: (_) => _refresh(),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _max,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Max amount', hintText: 'Any', isDense: true),
                    onChanged: (_) => _refresh(),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Then', style: muted),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(category == null ? Icons.category_outlined : categoryIcon(category.iconKey)),
              title: Text(category?.name ?? 'Choose a category'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                final picked = await showCategoryPicker(context, incoming: false);
                if (picked?.categoryId != null) {
                  _categoryId = picked!.categoryId;
                  _refresh();
                }
              },
            ),
            FutureBuilder(
              future: _matches,
              builder: (context, snap) {
                final m = snap.data;
                return Text(
                  m == null
                      ? ' '
                      : 'Matches ${m.all} transaction${m.all == 1 ? '' : 's'} · ${m.uncategorized} uncategorised',
                  style: muted,
                );
              },
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Also categorise matching uncategorised transactions'),
              value: _applyExisting,
              onChanged: (v) => setState(() => _applyExisting = v),
            ),
            const SizedBox(height: 8),
            FilledButton(onPressed: draft == null ? null : _save, child: const Text('Save rule')),
            if (widget.rule != null)
              TextButton(
                onPressed: _delete,
                style: TextButton.styleFrom(foregroundColor: PloutosColors.outflow),
                child: const Text('Delete rule'),
              ),
          ],
        ),
      ),
    );
  }
}
