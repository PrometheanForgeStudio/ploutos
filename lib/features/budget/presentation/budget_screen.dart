import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/database/app_database.dart' show Category;
import '../../../core/money/money.dart';
import '../../../core/providers.dart';
import '../../../core/theme/ploutos_theme.dart';
import '../../../core/widgets/category_icon.dart';
import '../../../core/widgets/common.dart';
import '../../budget/data/budget_repository.dart';
import '../../categories/data/categories_repository.dart';
import '../../transactions/presentation/category_picker.dart';

/// Envelope budget screen: Ready to Assign, per-category allocations with
/// spending progress, overspent warnings, and allocation editor.
class BudgetScreen extends ConsumerWidget {
  const BudgetScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(budgetMonthProvider);
    final rta = ref.watch(readyToAssignProvider);
    final envelopes = ref.watch(envelopeStateProvider);
    final groups = ref.watch(categoriesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Budget'),
        actions: [
          IconButton(
            tooltip: 'Previous month',
            icon: const Icon(Icons.chevron_left),
            onPressed: () => ref.read(budgetMonthProvider.notifier).shift(-1),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Center(child: Text(_formatMonth(month), style: Theme.of(context).textTheme.titleMedium)),
          ),
          IconButton(
            tooltip: 'Next month',
            icon: const Icon(Icons.chevron_right),
            onPressed: () {
              final now = DateTime.now();
              if (month.year < now.year || (month.year == now.year && month.month < now.month)) {
                ref.read(budgetMonthProvider.notifier).shift(1);
              }
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
        children: [
          _ReadyToAssignCard(rta: rta),
          const SizedBox(height: 16),
          _EnvelopesList(envelopes: envelopes, groups: groups),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showAllocationDialog(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Assign money'),
      ),
    );
  }

  static String _formatMonth(DateTime d) => '${_monthName(d.month)} ${d.year}';

  static String _monthName(int m) => const [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ][m - 1];

  void _showAllocationDialog(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(context: context, isScrollControlled: true, builder: (_) => const _AllocationEditor());
  }
}

/// Ready to Assign card showing income received vs assigned total.
class _ReadyToAssignCard extends ConsumerWidget {
  const _ReadyToAssignCard({required this.rta});

  final AsyncValue<ReadyToAssign> rta;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return rta.when(
      loading: () => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 16),
              Text('Ready to Assign', style: Theme.of(context).textTheme.titleMedium),
            ],
          ),
        ),
      ),
      error: (e, _) => Card(
        color: PloutosColors.outflow.withValues(alpha: 0.1),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text('Error: $e', style: TextStyle(color: PloutosColors.outflow)),
        ),
      ),
      data: (rtaValue) {
        final isNegative = rtaValue.value.isNegative;
        final color = isNegative ? PloutosColors.outflow : PloutosColors.inflow;

        return Card(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: color, width: 2),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(isNegative ? Icons.warning_amber_rounded : Icons.check_circle_outline, color: color, size: 24),
                    const SizedBox(width: 12),
                    Text(
                      'Ready to Assign',
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(color: color, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                AmountText(rtaValue.value, style: Theme.of(context).textTheme.displayMedium?.copyWith(color: color)),
                const SizedBox(height: 8),
                Row(
                  children: [
                    _RtaDetail(label: 'Income received', amount: rtaValue.incomeReceived, color: PloutosColors.inflow),
                    const SizedBox(width: 24),
                    _RtaDetail(
                      label: 'Assigned to envelopes',
                      amount: rtaValue.assignedTotal,
                      color: PloutosColors.outflow,
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _RtaDetail extends StatelessWidget {
  const _RtaDetail({required this.label, required this.amount, required this.color});

  final String label;
  final Money amount;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: PloutosColors.mutedInk);
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: muted),
          const SizedBox(height: 4),
          AmountText(amount, style: Theme.of(context).textTheme.titleMedium?.copyWith(color: color)),
        ],
      ),
    );
  }
}

/// Envelope list grouped by category group.
class _EnvelopesList extends ConsumerWidget {
  const _EnvelopesList({required this.envelopes, required this.groups});

  final AsyncValue<List<CategorySpending>> envelopes;
  final AsyncValue<List<CategoryGroupWithCategories>> groups;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return envelopes.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Error: $e')),
      data: (envList) {
        return groups.when(
          data: (groupList) {
            final envMap = {for (final e in envList) e.categoryId: e};

            final expenseGroups = groupList.where((g) => g.categories.any((c) => c.kind == 'expense')).toList();

            if (expenseGroups.isEmpty) {
              return const EmptyState(
                icon: Icons.account_balance_wallet_outlined,
                title: 'No envelopes yet',
                message: 'Create expense categories first, then assign money to them.',
              );
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final g in expenseGroups) _GroupEnvelopes(group: g, envMap: envMap)],
            );
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Center(child: Text('Error: $e')),
        );
      },
    );
  }
}

class _GroupEnvelopes extends StatelessWidget {
  const _GroupEnvelopes({required this.group, required this.envMap});

  final CategoryGroupWithCategories group;
  final Map<String, CategorySpending> envMap;

  @override
  Widget build(BuildContext context) {
    final expenseCats = group.categories.where((c) => c.kind == 'expense').toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(group.group.name),
        Card(
          child: Column(
            children: [
              for (final cat in expenseCats)
                if (envMap.containsKey(cat.id)) _EnvelopeTile(category: cat, spending: envMap[cat.id]!),
            ],
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

class _EnvelopeTile extends ConsumerWidget {
  const _EnvelopeTile({required this.category, required this.spending});

  final Category category;
  final CategorySpending spending;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assigned = spending.assigned;
    final spent = spending.spent;
    final remaining = spending.remaining;
    final isOverspent = spending.isOverspent;
    final progress = assigned.minor > 0 ? (spent.minor / assigned.minor).clamp(0.0, 1.0) : 0.0;

    final progressColor = isOverspent ? PloutosColors.outflow : PloutosColors.gold;

    return ListTile(
      leading: Icon(categoryIcon(category.iconKey), color: PloutosColors.gold),
      title: Row(
        children: [
          Expanded(child: Text(category.name)),
          if (isOverspent)
            Container(
              margin: const EdgeInsets.only(left: 8),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: PloutosColors.outflow.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'Overspent',
                style: Theme.of(context).textTheme.labelSmall
                    ?.copyWith(color: PloutosColors.outflow, fontWeight: FontWeight.w600),
              ),
            ),
        ],
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text('Assigned: ', style: Theme.of(context).textTheme.bodySmall),
                        AmountText(assigned, style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Text('Spent: ', style: Theme.of(context).textTheme.bodySmall),
                        AmountText(-spent, style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  AmountText(
                    remaining,
                    style: Theme.of(context).textTheme.titleSmall
                        ?.copyWith(color: isOverspent ? PloutosColors.outflow : PloutosColors.inflow),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    assigned.minor > 0 ? '${(progress * 100).toStringAsFixed(0)}% used' : 'Not funded',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: isOverspent ? PloutosColors.outflow : PloutosColors.mutedInk),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 6,
              color: progressColor,
              backgroundColor: PloutosColors.surfaceHigh,
            ),
          ),
        ],
      ),
      onTap: () => _showAllocationDialog(context, ref),
    );
  }

  void _showAllocationDialog(BuildContext context, WidgetRef ref) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => _AllocationEditor(categoryId: category.id, categoryName: category.name),
    );
  }
}

/// Bottom sheet to edit an envelope allocation.
class _AllocationEditor extends ConsumerStatefulWidget {
  const _AllocationEditor({this.categoryId, this.categoryName});

  final String? categoryId;
  final String? categoryName;

  @override
  ConsumerState<_AllocationEditor> createState() => _AllocationEditorState();
}

class _AllocationEditorState extends ConsumerState<_AllocationEditor> {
  late final TextEditingController _controller;
  String? _categoryId;
  String? _categoryName;
  Money? _currentAllocation;

  @override
  void initState() {
    super.initState();
    _categoryId = widget.categoryId;
    _categoryName = widget.categoryName;
    _controller = TextEditingController();
    _loadCurrentAllocation();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentAllocation() async {
    if (_categoryId == null) return;
    final month = ref.read(budgetMonthProvider);
    final m = '${month.year}-${month.month.toString().padLeft(2, '0')}';
    final repo = ref.read(budgetRepositoryProvider);
    final allocations = await repo.getAllocationsMap(m);
    if (allocations.containsKey(_categoryId)) {
      _currentAllocation = allocations[_categoryId]!;
      final digits = Money.minorUnitDigits(_currentAllocation!.currency);
      final s = _currentAllocation!.minor.toString().padLeft(digits + 1, '0');
      _controller.text = '${s.substring(0, s.length - digits)}.${s.substring(s.length - digits)}';
      setState(() {});
    }
  }

  Future<void> _pickCategory() async {
    final picked = await showCategoryPicker(context, incoming: false);
    if (picked?.categoryId != null) {
      _categoryId = picked!.categoryId;
      final groups = ref.read(categoriesProvider).value ?? const [];
      final cat = groups.expand((g) => g.categories).firstWhere((c) => c.id == _categoryId);
      _categoryName = cat.name;
      _controller.clear();
      _currentAllocation = null;
      await _loadCurrentAllocation();
    }
  }

  @override
  Widget build(BuildContext context) {
    final rtaAsync = ref.watch(readyToAssignProvider);
    final rta = rtaAsync.maybeWhen(data: (v) => v, orElse: () => null);
    final canSave = _categoryId != null && _controller.text.trim().isNotEmpty;

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.categoryId == null ? 'Assign to new envelope' : 'Edit allocation',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 16),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.category_outlined),
              title: Text(_categoryName ?? 'Choose a category'),
              trailing: const Icon(Icons.chevron_right),
              onTap: _pickCategory,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _controller,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(
                labelText: 'Amount',
                hintText: '0.00',
                prefixText: '${ref.watch(baseCurrencyProvider)} ',
                isDense: true,
              ),
              onChanged: (_) => setState(() {}),
            ),
            if (rta != null) ...[
              const SizedBox(height: 12),
              Text(
                'Ready to Assign: ${rta.value.format()}',
                style: Theme.of(context).textTheme.bodySmall
                    ?.copyWith(color: rta.value.isNegative ? PloutosColors.outflow : PloutosColors.inflow),
              ),
            ],
            if (_currentAllocation != null) ...[
              const SizedBox(height: 8),
              Text(
                'Current: ${_currentAllocation!.format()}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: PloutosColors.mutedInk),
              ),
            ],
            const SizedBox(height: 16),
            FilledButton(onPressed: canSave ? _save : null, child: const Text('Save')),
          ],
        ),
      ),
    );
  }

  Future<void> _save() async {
    final repo = ref.read(budgetRepositoryProvider);
    final month = ref.read(budgetMonthProvider);
    final m = '${month.year}-${month.month.toString().padLeft(2, '0')}';
    final amount = Money.tryParse(_controller.text, ref.read(baseCurrencyProvider));
    if (amount == null) return;

    await repo.setAllocation(_categoryId!, m, amount);
    if (mounted) Navigator.pop(context);
  }
}
