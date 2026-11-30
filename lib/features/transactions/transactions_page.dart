import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/category_icons.dart';
import '../../core/format.dart';
import '../../data/models.dart';
import '../../data/providers.dart';
import '../installments/installments_tab.dart';
import '../subscriptions/subscriptions_tab.dart';
import 'transaction_form.dart';

/// Page Dépenses : transactions, abonnements, échelonnements.
class TransactionsPage extends StatelessWidget {
  const TransactionsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: 0,
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Transactions'),
              Tab(text: 'Abonnements'),
              Tab(text: 'Échelonnements'),
            ],
          ),
        ),
        body: const TabBarView(
          children: [TransactionsTab(), SubscriptionsTab(), InstallmentsTab()],
        ),
      ),
    );
  }
}

/// Transactions du mois en cours, ou de l'historique (un mois ou tous),
/// filtrables par catégorie.
class TransactionsTab extends ConsumerStatefulWidget {
  const TransactionsTab({super.key});

  @override
  ConsumerState<TransactionsTab> createState() => _TransactionsTabState();
}

class _TransactionsTabState extends ConsumerState<TransactionsTab> {
  bool _currentOnly = true;
  DateTime? _month; // hors mois en cours ; null : tous les mois
  String? _category; // null : toutes

  @override
  Widget build(BuildContext context) {
    final currentMonth = ref.watch(currentMonthProvider).value;
    final months = ref.watch(monthsProvider).value ?? const <DateTime>[];
    final budgets = ref.watch(budgetsProvider).value ?? const <Budget>[];
    final month = _currentOnly ? currentMonth : _month;

    return Scaffold(
      floatingActionButton: FloatingActionButton(
        tooltip: 'Ajouter',
        onPressed: budgets.isEmpty
            ? null
            : () => showTransactionForm(context, budgets: budgets),
        child: const Icon(Icons.add),
      ),
      body: currentMonth == null
          ? const Center(child: CircularProgressIndicator())
          : Column(
              children: [
                _Totals(filter: (month: month, category: _category)),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                  child: Row(
                    children: [
                      FilterChip(
                        label: const Text('Mois en cours'),
                        tooltip: monthLabel(currentMonth),
                        selected: _currentOnly,
                        onSelected: (v) => setState(() {
                          _currentOnly = v;
                          _month = null;
                        }),
                      ),
                      const SizedBox(width: 12),
                      if (!_currentOnly) ...[
                        Expanded(
                          child: DropdownButtonFormField<DateTime?>(
                            initialValue: _month,
                            decoration: const InputDecoration(
                              labelText: 'Mois',
                              isDense: true,
                            ),
                            isExpanded: true,
                            items: [
                              const DropdownMenuItem(child: Text('Tous')),
                              for (final m in months)
                                DropdownMenuItem(
                                  value: m,
                                  child: Text(monthLabel(m)),
                                ),
                            ],
                            onChanged: (m) => setState(() => _month = m),
                          ),
                        ),
                        const SizedBox(width: 12),
                      ],
                      Expanded(
                        child: DropdownButtonFormField<String?>(
                          initialValue: _category,
                          decoration: const InputDecoration(
                            labelText: 'Catégorie',
                            isDense: true,
                          ),
                          isExpanded: true,
                          items: [
                            const DropdownMenuItem(child: Text('Toutes')),
                            for (final b in budgets)
                              DropdownMenuItem(
                                value: b.category,
                                child: Text(
                                  b.category,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (c) => setState(() => _category = c),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: _TransactionList(
                    filter: (month: month, category: _category),
                    budgets: budgets,
                  ),
                ),
              ],
            ),
    );
  }
}

/// Totaux du mois filtré, revenus à part (ils ne viennent pas en déduction) :
/// « Total » toutes les dépenses, hors budget compris ; « Dépenses nettes »
/// sans les hors budget (ce qui est vraiment dépensé).
class _Totals extends ConsumerWidget {
  const _Totals({required this.filter});

  final TransactionFilter filter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(transactionsProvider(filter)).value;
    if (filter.month == null || items == null) return const SizedBox.shrink();
    final theme = Theme.of(context);

    double sum(bool Function(Transaction) keep) =>
        items.where(keep).fold<double>(0, (total, t) => total + t.amount);
    bool expense(Transaction t) => t.type == TransactionType.depense;

    Widget row(String label, double value, {Color? color}) {
      final style = theme.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.bold,
        color: color,
      );
      return ListTile(
        dense: true,
        title: Text(label, style: style),
        trailing: Text(euro(value), style: style),
      );
    }

    return Column(
      children: [
        row('Total', sum(expense)),
        row(
          'Revenus',
          sum((t) => t.type == TransactionType.revenu),
          color: Colors.green.shade600,
        ),
        row(
          'Dépenses nettes',
          sum((t) => expense(t) && !t.horsBudget),
          color: theme.colorScheme.primary,
        ),
        const Divider(height: 1),
      ],
    );
  }
}

class _TransactionList extends ConsumerWidget {
  const _TransactionList({required this.filter, required this.budgets});

  final TransactionFilter filter;
  final List<Budget> budgets;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final transactions = ref.watch(transactionsProvider(filter));
    final projects = {
      for (final p
          in ref.watch(savingsProjectsProvider).value ??
              const <SavingsProject>[])
        p.id: p.name,
    };

    return transactions.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Chargement impossible : $e')),
      data: (all) {
        // Salaire, compte commun et virements d'épargne : pas des dépenses.
        final items = all.where((t) => !t.isMovement).toList();
        if (items.isEmpty) {
          return Center(
            child: Text(
              filter.month == null
                  ? 'Aucune transaction'
                  : 'Aucune transaction ce mois-ci',
            ),
          );
        }

        final icons = {for (final b in budgets) b.category: b.icon};

        final children = <Widget>[];
        DateTime? day;
        for (final t in items) {
          if (t.date != day) {
            day = t.date;
            children.add(_DayHeader(day));
          }
          children.add(
            _TransactionTile(
              transaction: t,
              icon: icons[t.category],
              fundedBy: projects[t.fundedByProjectId],
              onTap: t.editable
                  ? () => showTransactionForm(
                      context,
                      budgets: budgets,
                      existing: t,
                    )
                  : null,
            ),
          );
        }

        return RefreshIndicator(
          onRefresh: () => ref.refresh(transactionsProvider(filter).future),
          child: ListView(
            padding: const EdgeInsets.only(bottom: 88),
            children: children,
          ),
        );
      },
    );
  }
}

class _DayHeader extends StatelessWidget {
  const _DayHeader(this.day);

  final DateTime day;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
      child: Text(
        dayLabel(day),
        style: theme.textTheme.labelLarge?.copyWith(
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

class _TransactionTile extends StatelessWidget {
  const _TransactionTile({
    required this.transaction,
    required this.icon,
    required this.onTap,
    this.fundedBy,
  });

  final Transaction transaction;
  final String? icon;
  final VoidCallback? onTap;

  /// Projet qui finance la dépense hors budget.
  final String? fundedBy;

  @override
  Widget build(BuildContext context) {
    final t = transaction;
    final theme = Theme.of(context);
    final positive = t.signedAmount > 0;

    final leading = switch (t.type) {
      TransactionType.transfertEpargne => Icons.savings,
      TransactionType.retraitEpargne => Icons.savings_outlined,
      TransactionType.revenu when t.category == null => Icons.payments,
      TransactionType.salaire => Icons.work_outline,
      TransactionType.transfert => Icons.call_split,
      _ => categoryIcon(icon),
    };
    final title = t.label.isNotEmpty ? t.label : (t.category ?? 'Revenu');
    final details = [
      ?t.category,
      if (t.horsBudget) 'hors budget',
      if (fundedBy != null)
        t.fundedAmount == null
            ? 'financée par $fundedBy'
            : '${euro(t.fundedAmount!)} financés par $fundedBy',
      if (t.immediate && t.type == TransactionType.depense) 'débit immédiat',
      if (t.shiftedMonth) 'compte en ${monthLabel(t.month).toLowerCase()}',
      if (t.installments != null) 'étalée sur ${t.installments} mois',
      if (t.settled) 'réglée',
    ];

    return ListTile(
      leading: CircleAvatar(child: Icon(leading, size: 20)),
      title: Text(title, overflow: TextOverflow.ellipsis),
      subtitle: details.isEmpty ? null : Text(details.join(' · ')),
      trailing: Text(
        '${positive ? '+' : '−'} ${euro(t.amount)}',
        style: theme.textTheme.bodyLarge?.copyWith(
          color: positive ? Colors.green.shade600 : null,
          fontWeight: FontWeight.w500,
        ),
      ),
      onTap: onTap,
    );
  }
}
