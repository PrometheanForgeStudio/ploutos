import 'package:drift/drift.dart';
import 'package:rxdart/rxdart.dart';

import '../../../core/database/app_database.dart';
import '../../../core/money/money.dart';

/// A budget allocation for one category in one month.
class EnvelopeAllocation {
  const EnvelopeAllocation({required this.categoryId, required this.month, required this.assigned});

  final String categoryId;
  final String month; // 'YYYY-MM'
  final Money assigned;
}

/// Spending by category for a given month (from transactions).
class CategorySpending {
  const CategorySpending({required this.categoryId, required this.spent, required this.assigned});

  final String categoryId;
  final Money spent;
  final Money assigned;

  Money get remaining => assigned - spent;
  bool get isOverspent => remaining.minor < 0;
}

/// Ready to Assign = income received − assigned to envelopes.
class ReadyToAssign {
  const ReadyToAssign({required this.incomeReceived, required this.assignedTotal});

  final Money incomeReceived;
  final Money assignedTotal;

  Money get value => incomeReceived - assignedTotal;
}

class BudgetRepository {
  BudgetRepository(this._db);
  final AppDatabase _db;

  /// Upsert an allocation for a category in a month.
  Future<void> setAllocation(String categoryId, String month, Money amount) async {
    await _db
        .into(_db.budgetAllocations)
        .insertOnConflictUpdate(
          BudgetAllocationsCompanion.insert(categoryId: categoryId, month: month, assignedMinor: amount.minor),
        );
  }

  /// Get all allocations for a month.
  Stream<List<EnvelopeAllocation>> watchAllocations(String month) {
    final q = _db.select(_db.budgetAllocations).join([
      innerJoin(_db.categories, _db.categories.id.equalsExp(_db.budgetAllocations.categoryId)),
    ])..where(_db.budgetAllocations.month.equals(month));
    return q.watch().map(
      (rows) => [
        for (final r in rows)
          EnvelopeAllocation(
            categoryId: r.readTable(_db.budgetAllocations).categoryId,
            month: r.readTable(_db.budgetAllocations).month,
            assigned: Money(r.readTable(_db.budgetAllocations).assignedMinor, 'EUR'),
          ),
      ],
    );
  }

  /// Get all allocations for a month as a map for quick lookup.
  Future<Map<String, Money>> getAllocationsMap(String month) async {
    final rows = await (_db.select(_db.budgetAllocations)..where((a) => a.month.equals(month))).get();
    return {for (final r in rows) r.categoryId: Money(r.assignedMinor, 'EUR')};
  }

  /// Spending per expense category for a month (booked, non-transfer).
  Stream<Map<String, Money>> watchSpendingByCategory(String currency, DateTime from, DateTime to) {
    final q =
        _db.select(_db.transactions).join([
          leftOuterJoin(_db.categories, _db.categories.id.equalsExp(_db.transactions.categoryId)),
        ])..where(
          _db.transactions.currency.equals(currency) &
              _db.transactions.status.equals('booked') &
              _db.transactions.transferPairId.isNull() &
              _db.transactions.bookedOn.isBiggerOrEqualValue(from) &
              _db.transactions.bookedOn.isSmallerThanValue(to),
        );
    return q.watch().map((rows) {
      final map = <String, int>{};
      for (final r in rows) {
        final tx = r.readTable(_db.transactions);
        final cat = r.readTableOrNull(_db.categories);
        // Only count spending: expense categories or negative amounts
        final isSpending = cat != null ? cat.kind == 'expense' : tx.amountMinor < 0;
        if (isSpending && tx.amountMinor < 0) {
          map[cat?.id ?? 'uncategorized'] = (map[cat?.id ?? 'uncategorized'] ?? 0) - tx.amountMinor;
        }
      }
      return {for (final e in map.entries) e.key: Money(e.value, currency)};
    });
  }

  /// Income received in a month (booked, non-transfer).
  Stream<Money> watchIncomeReceived(String currency, DateTime from, DateTime to) {
    final q =
        _db.select(_db.transactions).join([
          leftOuterJoin(_db.categories, _db.categories.id.equalsExp(_db.transactions.categoryId)),
        ])..where(
          _db.transactions.currency.equals(currency) &
              _db.transactions.status.equals('booked') &
              _db.transactions.transferPairId.isNull() &
              _db.transactions.bookedOn.isBiggerOrEqualValue(from) &
              _db.transactions.bookedOn.isSmallerThanValue(to),
        );
    return q.watch().map((rows) {
      var total = 0;
      for (final r in rows) {
        final tx = r.readTable(_db.transactions);
        final cat = r.readTableOrNull(_db.categories);
        final isIncome = cat != null ? cat.kind == 'income' : tx.amountMinor > 0;
        if (isIncome && tx.amountMinor > 0) {
          total += tx.amountMinor;
        }
      }
      return Money(total, currency);
    });
  }

  /// Combined view: allocation + spending per category for a month.
  Stream<List<CategorySpending>> watchEnvelopeState(String currency, String month) {
    final start = DateTime(int.parse(month.substring(0, 4)), int.parse(month.substring(5, 7)), 1);
    final end = DateTime(start.year, start.month + 1, 1);
    final spendingStream = watchSpendingByCategory(currency, start, end);
    final allocationsStream = watchAllocations(month);
    return Rx.combineLatest2(spendingStream, allocationsStream, (spending, allocations) {
      final allCatIds = {
        ...spending.keys,
        ...{for (final a in allocations) a.categoryId},
      };
      return [
        for (final catId in allCatIds)
          CategorySpending(
            categoryId: catId,
            spent: spending[catId] ?? Money(0, currency),
            assigned: allocations
                .firstWhere(
                  (a) => a.categoryId == catId,
                  orElse: () => EnvelopeAllocation(categoryId: catId, month: month, assigned: Money(0, currency)),
                )
                .assigned,
          ),
      ]..sort((a, b) => b.assigned.minor.compareTo(a.assigned.minor));
    });
  }

  /// Ready to Assign for a month.
  Stream<ReadyToAssign> watchReadyToAssign(String currency, String month) {
    final start = DateTime(int.parse(month.substring(0, 4)), int.parse(month.substring(5, 7)), 1);
    final end = DateTime(start.year, start.month + 1, 1);
    final incomeStream = watchIncomeReceived(currency, start, end);
    final allocationsStream = watchAllocations(month);
    return Rx.combineLatest2(incomeStream, allocationsStream, (income, allocations) {
      final assignedTotal = allocations.fold<Money>(Money(0, currency), (a, b) => a + b.assigned);
      return ReadyToAssign(incomeReceived: income, assignedTotal: assignedTotal);
    });
  }
}
