// Modèles des tables et vues Supabase utilisées par l'app
// (docs/modele-donnees.md). Montants en double : les calculs de solde
// sont faits côté base, le client ne fait qu'afficher et saisir.

typedef Json = Map<String, dynamic>;

double _money(Object? v) => (v as num?)?.toDouble() ?? 0;
DateTime _date(Object? v) => DateTime.parse(v! as String);

/// `installment_plans(installments)` embarqué par PostgREST (objet ou liste).
int? _embeddedInstallments(Object? v) => switch (v) {
  {'installments': final int n} => n,
  [{'installments': final int n}, ...] => n,
  _ => null,
};

String dbDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

enum TransactionType {
  depense('depense'),
  revenu('revenu'),
  transfertEpargne('transfert_epargne'),
  retraitEpargne('retrait_epargne'),
  transfert('transfert'),
  salaire('salaire');

  const TransactionType(this.db);
  final String db;

  static TransactionType parse(String value) =>
      values.firstWhere((t) => t.db == value);
}

class Budget {
  const Budget({
    required this.id,
    required this.category,
    required this.monthlyAmount,
    required this.icon,
    required this.horsBudget,
  });

  factory Budget.fromJson(Json json) => Budget(
    id: json['id'] as String,
    category: json['category'] as String,
    monthlyAmount: _money(json['monthly_amount']),
    icon: json['icon'] as String,
    horsBudget: json['hors_budget'] as bool,
  );

  /// Budgets utilisés par les RPC : ni renommables ni supprimables.
  static const systemCategories = {'Abonnements'};

  final String id;
  final String category;
  final double monthlyAmount;
  final String icon;
  final bool horsBudget;

  bool get isSystem => systemCategories.contains(category);

  /// L'alloué d'« Abonnements » est calculé à partir des abonnements actifs.
  bool get hasComputedAmount => category == 'Abonnements';
}

/// Ligne de la vue `budget_status_current_month`.
class BudgetStatus {
  const BudgetStatus({
    required this.id,
    required this.category,
    required this.icon,
    required this.horsBudget,
    required this.allocated,
    required this.spent,
    required this.remaining,
    required this.reserved,
    required this.installmentSpent,
  });

  factory BudgetStatus.fromJson(Json json) => BudgetStatus(
    id: json['id'] as String,
    category: json['category'] as String,
    icon: json['icon'] as String,
    horsBudget: json['hors_budget'] as bool,
    allocated: _money(json['allocated']),
    spent: _money(json['spent']),
    remaining: _money(json['remaining']),
    reserved: _money(json['reserved']),
    installmentSpent: _money(json['installment_spent']),
  );

  final String id;
  final String category;
  final String icon;
  final bool horsBudget;
  final double allocated;
  final double spent;
  final double remaining;

  /// Abonnements de la catégorie pas encore prélevés ce mois-ci.
  final double reserved;

  /// Part du dépensé due aux mensualités d'étalement (déjà engagée).
  final double installmentSpent;
}

class Transaction {
  const Transaction({
    required this.id,
    required this.date,
    required this.type,
    required this.amount,
    required this.label,
    required this.category,
    required this.horsBudget,
    required this.settled,
    required this.installments,
    this.immediate = false,
    DateTime? month,
    this.reimbursesId,
    this.fundedByProjectId,
    this.fundedAmount,
  }) : month = month ?? date;

  factory Transaction.fromJson(Json json) => Transaction(
    id: json['id'] as String,
    date: _date(json['date']),
    type: TransactionType.parse(json['type'] as String),
    amount: _money(json['amount']),
    label: json['label'] as String,
    category: json['category'] as String?,
    horsBudget: json['hors_budget'] as bool,
    settled: json['settled'] as bool,
    installments: _embeddedInstallments(json['installment_plans']),
    immediate: json['immediate'] as bool,
    month: _date(json['month']),
    reimbursesId: json['reimburses_id'] as String?,
    fundedByProjectId: json['funded_by_project_id'] as String?,
    fundedAmount: json['funded_amount'] == null
        ? null
        : _money(json['funded_amount']),
  );

  final String id;
  final DateTime date;
  final TransactionType type;
  final double amount;
  final String label;
  final String? category;

  /// Exclue des budgets (mais déduite du courant) ; listée à la clôture.
  final bool horsBudget;
  final bool settled;

  /// Nombre de mois sur lesquels la dépense est étalée dans son budget.
  final int? installments;

  /// Débitée du compte courant dès la saisie, pas à la clôture.
  final bool immediate;

  /// Mois de débit : celui dont la clôture la réglera (1er du mois).
  final DateTime month;

  /// Retrait d'épargne : dépense hors budget qu'il finance.
  final String? reimbursesId;

  /// Hors budget : projet qui la finance à la clôture.
  final String? fundedByProjectId;

  /// Part financée par le projet ; null : la dépense entière.
  final double? fundedAmount;

  /// Montant que le projet financera (0 sans projet).
  double get fundedPart =>
      fundedByProjectId == null ? 0 : (fundedAmount ?? amount);

  /// Débitée avec un autre mois que celui de sa date.
  bool get shiftedMonth => month.year != date.year || month.month != date.month;

  /// Mouvement géré par la clôture ou un virement (salaire, compte commun,
  /// épargne) : ni une dépense ni un revenu du mois.
  bool get isMovement =>
      type != TransactionType.depense && type != TransactionType.revenu;

  /// Ce que la RLS laisse modifier au client.
  bool get editable =>
      !settled &&
      (type == TransactionType.depense || type == TransactionType.revenu);

  /// Montant signé du point de vue du compte courant.
  double get signedAmount => switch (type) {
    TransactionType.revenu ||
    TransactionType.retraitEpargne ||
    TransactionType.salaire => amount,
    _ => -amount,
  };
}

/// Ligne de la vue `current_month_summary`.
class MonthSummary {
  const MonthSummary({
    required this.month,
    required this.courant,
    required this.epargne,
    required this.unsettledExpenses,
    required this.safetyMargin,
    required this.suggestedSalary,
    required this.suggestedSharedTransfer,
    required this.budgetRemaining,
    required this.projectedSavings,
    required this.projectedSavingsBudgets,
    this.immediateExpenses = 0,
    this.horsBudgetExpenses = 0,
    this.fundedFromProjects = 0,
  });

  factory MonthSummary.fromJson(Json json) => MonthSummary(
    month: _date(json['month']),
    courant: _money(json['courant']),
    epargne: _money(json['epargne']),
    unsettledExpenses: _money(json['unsettled_expenses']),
    safetyMargin: _money(json['safety_margin']),
    suggestedSalary: _money(json['suggested_salary']),
    suggestedSharedTransfer: _money(json['suggested_shared_transfer']),
    budgetRemaining: _money(json['budget_remaining']),
    projectedSavings: _money(json['projected_savings']),
    projectedSavingsBudgets: _money(json['projected_savings_budgets']),
    immediateExpenses: _money(json['immediate_expenses']),
    horsBudgetExpenses: _money(json['hors_budget_expenses']),
    fundedFromProjects: _money(json['funded_from_projects']),
  );

  final DateTime month;
  final double courant;
  final double epargne;

  /// Dépenses − revenus non réglés, déduits à la prochaine transition
  /// (sans hors budget ni débit immédiat).
  final double unsettledExpenses;

  /// Débits immédiats du mois : déjà sortis du courant.
  final double immediateExpenses;

  /// Hors budget du mois (dépenses − revenus), déjà compris dans les
  /// dépenses à régler.
  final double horsBudgetExpenses;

  /// Hors budget que les projets financeront à la clôture (plafonné à ce
  /// que chacun contient) : ne diminue pas l'épargne prévue.
  final double fundedFromProjects;

  final double safetyMargin;

  /// Salaire et virement commun habituels (réglages, sinon mois en cours).
  final double suggestedSalary;
  final double suggestedSharedTransfer;

  /// Ce qui reste dans les enveloppes (abonnements à venir compris).
  final double budgetRemaining;

  /// Ce que la prochaine clôture épargnera au rythme actuel ; négatif : le
  /// courant passera d'autant sous la marge.
  final double projectedSavings;

  /// Même chose si les budgets sont dépensés jusqu'au bout.
  final double projectedSavingsBudgets;

  /// Salaire habituel pas encore renseigné : l'épargne prévue n'a pas de sens.
  bool get needsSalary => suggestedSalary <= 0;

  DateTime get nextMonth => DateTime(month.year, month.month + 1);
}

/// Mouvement d'un projet d'épargne : versement (+) ou retrait (−).
typedef ProjectMovement = ({String projectId, DateTime date, double amount});

/// Résultat (ou aperçu) de `close_month`.
class CloseResult {
  const CloseResult({
    required this.totalExpenses,
    required this.totalSavings,
    required this.courant,
    this.funded = 0,
  });

  factory CloseResult.fromJson(Json json) => CloseResult(
    totalExpenses: _money(json['total_expenses']),
    totalSavings: _money(json['total_savings']),
    courant: _money(json['courant']),
    funded: _money(json['funded']),
  );

  final double totalExpenses;
  final double totalSavings;
  final double courant;

  /// Hors budget financés par les projets.
  final double funded;
}

/// Résultat de `rebalance_from_safety_fund`.
class RebalanceResult {
  const RebalanceResult({required this.withdrawn, required this.remaining});

  factory RebalanceResult.fromJson(Json json) => RebalanceResult(
    withdrawn: _money(json['withdrawn']),
    remaining: _money(json['remaining']),
  );

  final double withdrawn;
  final double remaining;
}

/// Saisie d'une dépense ou d'un revenu (création si [id] est null).
class TransactionDraft {
  const TransactionDraft({
    this.id,
    required this.date,
    required this.type,
    required this.amount,
    required this.label,
    required this.category,
    required this.horsBudget,
    this.immediate = false,
    this.month,
    this.fundedByProjectId,
    this.fundedAmount,
  });

  final String? id;
  final DateTime date;
  final TransactionType type;
  final double amount;
  final String label;
  final String? category;
  final bool horsBudget;
  final bool immediate;

  /// Mois de débit ; null : la base prend le mois en cours.
  final DateTime? month;

  /// Hors budget : projet qui la finance, part financée (null : en entier).
  final String? fundedByProjectId;
  final double? fundedAmount;

  Json toJson() => {
    'date': dbDate(date),
    'type': type.db,
    'amount': amount,
    'label': label,
    'category': category,
    'hors_budget': horsBudget,
    'immediate': immediate,
    if (month != null) 'month': dbDate(month!),
    'funded_by_project_id': fundedByProjectId,
    'funded_amount': fundedAmount,
  };
}

class Subscription {
  const Subscription({
    required this.id,
    required this.name,
    required this.amount,
    required this.billingDay,
    required this.active,
    this.category = Subscription.defaultCategory,
    this.lastChargeDate,
  });

  factory Subscription.fromJson(Json json) => Subscription(
    id: json['id'] as String,
    name: json['name'] as String,
    category: json['category'] as String,
    amount: _money(json['amount']),
    billingDay: json['billing_day'] as int,
    active: json['active'] as bool,
    lastChargeDate: json['last_charge_date'] == null
        ? null
        : _date(json['last_charge_date']),
  );

  final String id;
  final String name;
  final double amount;
  final int billingDay;
  final bool active;

  /// Budget du prélèvement (ex. assurance moto → Véhicule).
  final String category;
  final DateTime? lastChargeDate;

  static const defaultCategory = 'Abonnements';

  /// Prochain prélèvement à partir de [today] : jour ramené en fin de mois,
  /// mois suivant si celui de [today] est déjà prélevé ou passé.
  DateTime nextCharge(DateTime today) {
    DateTime chargeIn(int year, int month) {
      final lastDay = DateTime(year, month + 1, 0).day;
      return DateTime(year, month, billingDay > lastDay ? lastDay : billingDay);
    }

    final thisMonth = chargeIn(today.year, today.month);
    final charged =
        lastChargeDate != null &&
        lastChargeDate!.year == today.year &&
        lastChargeDate!.month == today.month;
    final todayDate = DateTime(today.year, today.month, today.day);
    return charged || thisMonth.isBefore(todayDate)
        ? chargeIn(today.year, today.month + 1)
        : thisMonth;
  }
}

/// Ligne de la vue `installment_plans_status` : dépense étalée sur son budget.
class InstallmentPlan {
  const InstallmentPlan({
    required this.id,
    required this.label,
    required this.category,
    required this.date,
    required this.totalAmount,
    required this.installments,
    required this.monthlyAmount,
    required this.currentNumber,
    required this.remainingCount,
    required this.remainingAmount,
  });

  factory InstallmentPlan.fromJson(Json json) => InstallmentPlan(
    id: json['id'] as String,
    label: json['label'] as String,
    category: json['category'] as String,
    date: _date(json['date']),
    totalAmount: _money(json['total_amount']),
    installments: json['installments'] as int,
    monthlyAmount: _money(json['monthly_amount']),
    currentNumber: json['current_number'] as int,
    remainingCount: json['remaining_count'] as int,
    remainingAmount: _money(json['remaining_amount']),
  );

  final String id;
  final String label;
  final String category;
  final DateTime date;
  final double totalAmount;
  final int installments;
  final double monthlyAmount;

  /// Rang de la mensualité du mois en cours (> [installments] : terminé).
  final int currentNumber;
  final int remainingCount;

  /// Part de la dépense qui pèsera encore sur les budgets des mois suivants.
  final double remainingAmount;

  bool get finished => currentNumber >= installments;
}

/// Ligne de la vue `budget_lines_current_month` : contribution d'une
/// transaction au consommé d'un budget du mois en cours.
class BudgetLine {
  const BudgetLine({
    required this.transactionId,
    required this.date,
    required this.label,
    required this.type,
    required this.amount,
    required this.transactionAmount,
    required this.installmentNumber,
    required this.installments,
  });

  factory BudgetLine.fromJson(Json json) => BudgetLine(
    transactionId: json['transaction_id'] as String,
    date: _date(json['date']),
    label: json['label'] as String,
    type: TransactionType.parse(json['type'] as String),
    amount: _money(json['amount']),
    transactionAmount: _money(json['transaction_amount']),
    installmentNumber: json['installment_number'] as int?,
    installments: json['installments'] as int?,
  );

  final String transactionId;
  final DateTime date;
  final String label;
  final TransactionType type;

  /// Contribution au consommé : mensualité si étalée, négative pour un revenu.
  final double amount;
  final double transactionAmount;
  final int? installmentNumber;
  final int? installments;

  bool get isInstallment => installments != null;
}

enum DistributionMode {
  automatique,
  precis;

  String get db => name;
}

class SavingsProject {
  const SavingsProject({
    required this.id,
    required this.name,
    required this.percentage,
    required this.targetAmount,
    required this.currentAmount,
    required this.isDefault,
    required this.isSafetyFund,
    this.icon = 'flag',
  });

  factory SavingsProject.fromJson(Json json) => SavingsProject(
    id: json['id'] as String,
    name: json['name'] as String,
    percentage: _money(json['percentage']),
    targetAmount: json['target_amount'] == null
        ? null
        : _money(json['target_amount']),
    currentAmount: _money(json['current_amount']),
    isDefault: json['is_default'] as bool,
    isSafetyFund: json['is_safety_fund'] as bool,
    icon: json['icon'] as String,
  );

  final String id;
  final String name;
  final double percentage;
  final double? targetAmount;
  final double currentAmount;

  /// Épargne générale : reçoit le complément à 100 %, sans objectif.
  final bool isDefault;

  /// Fond de sécurité : reçoit les excédents, sert au rééquilibrage.
  final bool isSafetyFund;

  /// Nom d'icône (voir `categoryIcons`).
  final String icon;

  bool get isSystem => isDefault || isSafetyFund;
  bool get isFull => targetAmount != null && currentAmount >= targetAmount!;
}

/// Mois clôturé (`monthly_settlements` réglé).
class ClosedMonth {
  const ClosedMonth({
    required this.id,
    required this.month,
    required this.totalExpenses,
    required this.totalSavings,
    required this.specialMonth,
    required this.closingBalance,
  });

  factory ClosedMonth.fromJson(Json json) => ClosedMonth(
    id: json['id'] as String,
    month: _date(json['month']),
    totalExpenses: _money(json['total_expenses']),
    totalSavings: _money(json['total_savings']),
    specialMonth: json['special_month'] as bool,
    closingBalance: json['closing_balance'] == null
        ? null
        : _money(json['closing_balance']),
  );

  final String id;
  final DateTime month;
  final double totalExpenses;
  final double totalSavings;
  final bool specialMonth;

  /// Null pour une clôture antérieure au suivi des flux.
  final double? closingBalance;
}

enum FlowKind {
  opening,
  salary,
  income,
  funded,
  overdraft,
  expense,
  shared,
  savings,
  remaining,
  openingOverdraft;

  static FlowKind parse(String value) => switch (value) {
    'opening_overdraft' => openingOverdraft,
    _ => values.byName(value),
  };
}

/// Ligne de la vue `settlement_flows` : un flux d'une clôture.
class SettlementFlow {
  const SettlementFlow({
    required this.incoming,
    required this.kind,
    required this.label,
    required this.amount,
  });

  factory SettlementFlow.fromJson(Json json) => SettlementFlow(
    incoming: json['side'] == 'in',
    kind: FlowKind.parse(json['kind'] as String),
    label: json['label'] as String,
    amount: _money(json['amount']),
  );

  /// Entrée (d'où vient l'argent) ou sortie (où il est allé).
  final bool incoming;
  final FlowKind kind;
  final String label;
  final double amount;
}

/// Réglages de l'utilisateur (`settings`).
class Settings {
  const Settings({
    required this.defaultSalary,
    required this.defaultSharedTransfer,
    required this.safetyMargin,
  });

  factory Settings.fromJson(Json json) => Settings(
    defaultSalary: _money(json['default_salary']),
    defaultSharedTransfer: _money(json['default_shared_transfer']),
    safetyMargin: _money(json['safety_margin']),
  );

  final double defaultSalary;
  final double defaultSharedTransfer;
  final double safetyMargin;
}
