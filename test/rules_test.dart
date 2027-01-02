import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:ploutos/core/database/app_database.dart';
import 'package:ploutos/core/money/money.dart';
import 'package:ploutos/core/providers.dart';
import 'package:ploutos/core/security/key_vault.dart';
import 'package:ploutos/features/accounts/data/accounts_repository.dart';
import 'package:ploutos/features/accounts/domain/account_models.dart';
import 'package:ploutos/features/rules/data/rules_repository.dart';
import 'package:ploutos/features/rules/domain/rule_engine.dart';
import 'package:ploutos/features/transactions/data/transactions_repository.dart';
import 'package:ploutos/main.dart';

const subscriptions = 'grp_wants_3';
const dining = 'grp_wants_0';
const groceries = 'grp_needs_1';

void main() {
  late AppDatabase db;
  late RulesRepository rules;
  late TransactionsRepository txs;
  late String account;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    rules = RulesRepository(db);
    txs = TransactionsRepository(db);
    account = await AccountsRepository(db)
        .createManualAccount(name: 'Wallet', type: AccountType.checking, startingBalance: Money.zero('EUR'));
  });
  tearDown(() => db.close());

  Future<String> tx(String payee, int minor, {String? categoryId}) => txs.addManual(
    accountId: account,
    bookedOn: DateTime(2026, 3, 1),
    amount: Money(minor, 'EUR'),
    payee: payee,
    categoryId: categoryId,
  );

  Future<Transaction> row(String id) => (db.select(db.transactions)..where((t) => t.id.equals(id))).getSingle();

  RuleDraft draft(String pattern, String categoryId, {int? min, int? max}) => RuleDraft(
    field: 'payee',
    operator: 'contains',
    pattern: pattern,
    categoryId: categoryId,
    minAmountMinor: min,
    maxAmountMinor: max,
  );

  group('RulesRepository', () {
    test('new rules go last; reorder changes which rule wins', () async {
      final a = await rules.save(draft('uber', dining));
      final b = await rules.save(draft('uber eats', subscriptions));
      var all = await db.select(db.categoryRules).get();
      String? win() => RuleEngine.categorize(all, payee: 'Uber Eats Lisboa', description: '', amountMinor: -1500);
      expect(win(), dining);

      await rules.reorder([b, a]);
      all = await db.select(db.categoryRules).get();
      expect(win(), subscriptions);
      final listed = await rules.watchRules().first;
      expect(listed.map((r) => r.rule.id), [b, a]);
      expect(listed.first.category.id, subscriptions);
    });

    test('apply categorises only uncategorised, non-transfer rows', () async {
      final open = await tx('NETFLIX.COM', -799);
      final mine = await tx('Netflix gift', -2000, categoryId: groceries);
      final transfer = await tx('Netflix', -799);
      await (db.update(
        db.transactions,
      )..where((t) => t.id.equals(transfer))).write(const TransactionsCompanion(transferPairId: Value('pair')));
      final other = await tx('Pingo Doce', -2345);

      await rules.save(draft('netflix', subscriptions));
      expect(await rules.countMatches(draft('netflix', subscriptions)), (all: 3, uncategorized: 1));
      expect(await rules.applyToUncategorized(), 1);

      expect((await row(open)).categoryId, subscriptions);
      expect((await row(open)).categorySource, 'rule');
      expect((await row(mine)).categoryId, groceries);
      expect((await row(mine)).categorySource, 'user');
      expect((await row(transfer)).categoryId, isNull);
      expect((await row(other)).categoryId, isNull);
    });

    test('disabled rules and amount bounds are respected', () async {
      final small = await tx('Cafe Central', -350);
      final big = await tx('Cafe Central', -4500);
      final id = await rules.save(draft('cafe', dining, max: 1000));
      await rules.setEnabled(id, false);
      expect(await rules.applyToUncategorized(), 0);

      await rules.setEnabled(id, true);
      expect(await rules.applyToUncategorized(), 1);
      expect((await row(small)).categoryId, dining);
      expect((await row(big)).categoryId, isNull);
    });

    test('edit and delete', () async {
      final id = await rules.save(draft('spotify', dining));
      await rules.save(draft('spotify', subscriptions, min: 500), id: id);
      final r = (await db.select(db.categoryRules).get()).single;
      expect((r.categoryId, r.minAmountMinor), (subscriptions, 500));
      await rules.delete(id);
      expect(await db.select(db.categoryRules).get(), isEmpty);
    });

    test('invalid drafts are refused', () async {
      expect(draft('  ', dining).isValid, isFalse);
      expect(draft('x', dining, min: 500, max: 100).isValid, isFalse);
      expect(() => rules.save(draft('', dining)), throwsArgumentError);
    });
  });

  group('Rules UI', () {
    Future<void> settle(WidgetTester tester, bool Function() done) async {
      for (var i = 0; i < 50 && !done(); i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
    }

    Future<void> pump(WidgetTester tester, String location) async {
      await tester.binding.setSurfaceSize(const Size(430, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            keyVaultProvider.overrideWithValue(KeyVault(MemorySecretStore())),
          ],
          child: PloutosApp(initialLocation: location, syncOnStart: false),
        ),
      );
    }

    testWidgets('categorising a transaction offers a prefilled rule that also fixes the others', (tester) async {
      late String first, second;
      await tester.runAsync(() async {
        first = await tx('Netflix', -799);
        second = await tx('Netflix', -799);
      });
      await pump(tester, '/transactions');
      await settle(tester, () => find.text('Netflix').evaluate().length == 2);

      await tester.tap(find.text('Netflix').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Subscriptions'));
      await settle(tester, () => find.text('Create rule').evaluate().isNotEmpty);
      await tester.tap(find.text('Create rule'));
      await tester.pumpAndSettle();

      expect(find.text('New rule'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Netflix'), findsOneWidget);
      await settle(tester, () => find.textContaining('Matches 2').evaluate().isNotEmpty);
      expect(find.text('Matches 2 transactions · 1 uncategorised'), findsOneWidget);

      await tester.tap(find.text('Save rule'));
      await settle(tester, () => find.textContaining('Rule saved').evaluate().isNotEmpty);
      expect(find.text('Rule saved · categorised 1 transaction'), findsOneWidget);

      final rows = await tester.runAsync(() async => [await row(first), await row(second)]);
      expect(rows!.map((r) => r.categoryId), everyElement(subscriptions));
      expect(rows.map((r) => r.categorySource).toSet(), {'user', 'rule'});

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('rules screen lists, toggles and deletes rules', (tester) async {
      await tester.runAsync(() => rules.save(draft('netflix', subscriptions, min: 500)));
      await pump(tester, '/settings/rules');
      await settle(tester, () => find.text('Subscriptions').evaluate().isNotEmpty);
      expect(find.text('Payee contains "netflix", at least €5.00'), findsOneWidget);

      await tester.tap(find.byType(Switch));
      await settle(tester, () => false);
      expect((await tester.runAsync(() => db.select(db.categoryRules).getSingle()))!.isEnabled, isFalse);

      await tester.tap(find.text('Subscriptions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete rule'));
      await settle(tester, () => find.text('No rules yet').evaluate().isNotEmpty);
      expect(find.text('No rules yet'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
