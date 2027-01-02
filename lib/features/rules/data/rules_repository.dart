import 'package:drift/drift.dart';

import '../../../core/database/app_database.dart';
import '../../../core/ids.dart';
import '../domain/rule_engine.dart';

typedef RuleView = ({CategoryRule rule, Category category});

/// What the user edits; amounts are absolute bounds in minor units.
class RuleDraft {
  const RuleDraft({
    required this.field,
    required this.operator,
    required this.pattern,
    required this.categoryId,
    this.minAmountMinor,
    this.maxAmountMinor,
  });

  final String field;
  final String operator;
  final String pattern;
  final String categoryId;
  final int? minAmountMinor;
  final int? maxAmountMinor;

  bool get isValid =>
      pattern.trim().isNotEmpty &&
      (minAmountMinor == null || maxAmountMinor == null || minAmountMinor! <= maxAmountMinor!);

  CategoryRule toRule({String id = '', int priority = 0, bool isEnabled = true}) => CategoryRule(
    id: id,
    priority: priority,
    field: field,
    operator: operator,
    pattern: pattern.trim(),
    minAmountMinor: minAmountMinor,
    maxAmountMinor: maxAmountMinor,
    categoryId: categoryId,
    isEnabled: isEnabled,
  );
}

class RulesRepository {
  RulesRepository(this._db);
  final AppDatabase _db;

  /// Rules in evaluation order (the first match wins).
  Stream<List<RuleView>> watchRules() {
    final q = _db.select(_db.categoryRules).join([
      innerJoin(_db.categories, _db.categories.id.equalsExp(_db.categoryRules.categoryId)),
    ])..orderBy([OrderingTerm.asc(_db.categoryRules.priority), OrderingTerm.asc(_db.categoryRules.id)]);
    return q.watch().map(
      (rows) => [for (final r in rows) (rule: r.readTable(_db.categoryRules), category: r.readTable(_db.categories))],
    );
  }

  /// Creates a rule (evaluated after the existing ones) or updates [id].
  Future<String> save(RuleDraft d, {String? id}) async {
    if (!d.isValid) throw ArgumentError('Invalid rule');
    if (id != null) {
      await (_db.update(_db.categoryRules)..where((r) => r.id.equals(id))).write(
        CategoryRulesCompanion(
          field: Value(d.field),
          operator: Value(d.operator),
          pattern: Value(d.pattern.trim()),
          minAmountMinor: Value(d.minAmountMinor),
          maxAmountMinor: Value(d.maxAmountMinor),
          categoryId: Value(d.categoryId),
        ),
      );
      return id;
    }
    final max = _db.categoryRules.priority.max();
    final last = await (_db.selectOnly(_db.categoryRules)..addColumns([max])).map((r) => r.read(max)).getSingle();
    final ruleId = newId();
    await _db
        .into(_db.categoryRules)
        .insert(
          CategoryRulesCompanion.insert(
            id: ruleId,
            priority: Value((last ?? -1) + 1),
            field: d.field,
            operator: d.operator,
            pattern: d.pattern.trim(),
            minAmountMinor: Value(d.minAmountMinor),
            maxAmountMinor: Value(d.maxAmountMinor),
            categoryId: d.categoryId,
          ),
        );
    return ruleId;
  }

  Future<void> delete(String id) => (_db.delete(_db.categoryRules)..where((r) => r.id.equals(id))).go();

  Future<void> setEnabled(String id, bool enabled) => (_db.update(
    _db.categoryRules,
  )..where((r) => r.id.equals(id))).write(CategoryRulesCompanion(isEnabled: Value(enabled)));

  /// Stores [orderedIds] as the evaluation order.
  Future<void> reorder(List<String> orderedIds) => _db.transaction(() async {
    for (var i = 0; i < orderedIds.length; i++) {
      await (_db.update(
        _db.categoryRules,
      )..where((r) => r.id.equals(orderedIds[i]))).write(CategoryRulesCompanion(priority: Value(i)));
    }
  });

  /// Transactions [d] matches: all of them, and the uncategorised ones.
  Future<({int all, int uncategorized})> countMatches(RuleDraft d) async {
    if (!d.isValid) return (all: 0, uncategorized: 0);
    final rule = d.toRule();
    var all = 0, open = 0;
    for (final t in await _db.select(_db.transactions).get()) {
      if (RuleEngine.matches(rule, payee: t.payee, description: t.description, amountMinor: t.amountMinor)) {
        all++;
        if (_isOpen(t)) open++;
      }
    }
    return (all: all, uncategorized: open);
  }

  /// Runs the enabled rules over uncategorised transactions. Categories the
  /// user, the bank or AI chose are never replaced; transfers are skipped.
  /// Returns how many were categorised.
  Future<int> applyToUncategorized() => _db.transaction(() async {
    final rules = await _db.select(_db.categoryRules).get();
    if (rules.isEmpty) return 0;
    final open = await (_db.select(
      _db.transactions,
    )..where((t) => t.categoryId.isNull() & t.categorySource.equals('none') & t.transferPairId.isNull())).get();
    var n = 0;
    for (final t in open) {
      final id = RuleEngine.categorize(rules, payee: t.payee, description: t.description, amountMinor: t.amountMinor);
      if (id == null) continue;
      await (_db.update(_db.transactions)..where((r) => r.id.equals(t.id))).write(
        TransactionsCompanion(categoryId: Value(id), categorySource: const Value('rule')),
      );
      n++;
    }
    return n;
  });

  static bool _isOpen(Transaction t) => t.categoryId == null && t.categorySource == 'none' && t.transferPairId == null;
}
