# CLAUDE.md — FinFlow

Application perso de gestion de budget mensuel, pour un seul utilisateur au quotidien.
Client **Flutter** (Android d'abord, web ensuite) et backend **Supabase** (Postgres, Auth, RPC, pg_cron).
Tout est en **français** : code commenté en français, UI, messages d'erreur, commits, docs.

## À lire avant de toucher au métier
- [docs/spec-metier.md](docs/spec-metier.md) : **la référence**. Clôture de mois, épargne prévue, cascade d'épargne, hors budget, échelonnements, abonnements, mois de débit.
- [docs/modele-donnees.md](docs/modele-donnees.md) : tables, enums, vues, RPC, droits d'écriture du client.
- [docs/decisions/](docs/decisions/) : ADR numérotés (001 à 011). Plusieurs se révisent ou se remplacent : 008 → 010 → 011 pour le hors budget. **Lire le plus récent.**
- [docs/roadmap.md](docs/roadmap.md) : lots, avec des critères de fin.

## Architecture

**Règle d'or : la logique de soldes est dans Postgres, jamais dans le client.** Le client lit des vues et appelle des RPC. Il n'écrit directement que ce que les `grant` colonne par colonne autorisent (voir « Droits d'écriture du client » dans modele-donnees.md). `accounts.balance`, `settled` et les mouvements d'épargne ne passent que par les RPC.

### Supabase ([supabase/](supabase/))
- `migrations/` : migrations horodatées **append-only**. Une évolution crée une nouvelle migration qui fait `create or replace` des fonctions et des vues concernées. On ne modifie jamais une migration existante : elles sont déjà appliquées en prod. Chaque migration commence par un commentaire qui explique le pourquoi (et cite l'ADR).
- `tests/database/NN_*.test.sql` : tests **pgTAP**, un fichier par évolution (`begin; select plan(n); … rollback`). Ils créent un utilisateur dans `auth.users`, simulent le JWT avec `set_config('request.jwt.claims', …)` + `set local role authenticated`, puis vérifient les chiffres. Les exemples chiffrés de la spec doivent rester couverts.
- Conventions SQL : montants en `numeric(12,2)` ; mois = `date` au 1er du mois ; RLS `user_id = auth.uid()` partout ; FK composites `(fk, user_id)` ; vues en `security invoker`.
- Erreurs métier : `raise` avec un code `FF00x` et un message en français. Le client l'affiche tel quel ([lib/core/errors.dart](lib/core/errors.dart)).
- RPC principales : `close_month` / `preview_close_month`, `rebalance_from_safety_fund`, `distribute_savings`, `save_to_savings`, `withdraw_from_savings`, `complete_onboarding`, `generate_subscription_charges` (pg_cron quotidien).
- Vue centrale : `current_month_summary` (soldes, épargne prévue). Elle alimente le Dashboard et le widget Android.

### Flutter ([lib/](lib/))
- `core/` : env (`--dart-define`), router go_router (redirections login → hors-ligne → onboarding), thème, formatage fr_FR, widgets partagés, synchro du widget d'accueil.
- `data/models.dart` : modèles **écrits à la main**, avec `fromJson` (le CLI Supabase ne génère pas de Dart). Chaque colonne ou vue ajoutée doit être reportée ici.
- `data/repository.dart` : `FinflowRepository`, le seul endroit qui parle à Supabase (tables, vues, `rpc`).
- `data/providers.dart` : providers **Riverpod 3** (`FutureProvider`) qui dépendent de l'utilisateur connecté. Après une écriture, appeler `invalidateMonthData(ref)` (ou `invalidateAll(ref)` après une clôture). Tout nouveau provider de données du mois doit être ajouté à ces fonctions.
- `features/<page>/` : une page par dossier (dashboard, transactions, budgets, savings, distribution, subscriptions, installments, onboarding, settings, auth, shell).
- Widget Android natif en Kotlin : [android/app/src/main/kotlin/com/thomasbusin/finflow/FinflowWidgetProvider.kt](android/app/src/main/kotlin/com/thomasbusin/finflow/FinflowWidgetProvider.kt). Il reçoit ses données via `home_widget` ([lib/core/home_widget_sync.dart](lib/core/home_widget_sync.dart)).
- Analyse stricte ([analysis_options.yaml](analysis_options.yaml)) : `strict-casts`, `strict-inference`, `strict-raw-types`, guillemets simples, `prefer_final_locals`, `unawaited_futures`.

## Commandes
```sh
supabase start                                   # Supabase local (Docker requis)
supabase test db                                 # tests pgTAP
flutter analyze && flutter test                  # client
flutter run -d chrome --dart-define-from-file=env/local.json
```
Prod (Supabase Cloud, déploiement web sur le VPS, APK) : voir [README.md](README.md). `env/*.json` n'est pas versionné, seul `env/local.example.json` l'est.

**Deux machines : macOS et Windows.** Tout doit marcher sur les deux.
- Pas de commande propre à un OS dans les scripts ou la doc sans sa variante pour l'autre (exemple dans le README : mot de passe de la base dans le trousseau macOS / fichier DPAPI sous Windows).
- Les scripts `.sh` doivent tourner sous Git Bash (pas de `rsync` sous Windows, d'où le repli tar + ssh dans `deploy.sh`).
- Les fins de ligne sont LF partout ([.gitattributes](.gitattributes)).
- L'APK release est signé par `android/key.properties` s'il existe : une même clé sur les deux machines, sinon Android refuse la mise à jour.
- Les fichiers non versionnés à recopier d'une machine à l'autre sont listés dans le README.
- Avant de lancer une commande, vérifier que l'outil est installé (`flutter`, `supabase`, `adb`) et que `env/*.json` existe. Ne pas présumer que les tests ont tourné.

## Façon de travailler (d'après l'historique)
- Une évolution métier touche en général, dans un même commit : la migration SQL, un test pgTAP, `models.dart`, `repository.dart`, les providers, l'UI, et **les docs** (spec-metier, modele-donnees, et un ADR si une règle change). Garder la spec à jour : elle doit décrire le comportement réel.
- Pour un changement de règle, écrire un nouvel ADR (`NNN-titre.md`, daté) et marquer en tête de l'ancien qu'il est révisé ou remplacé.
- Écrire les tests SQL d'abord pour la logique de soldes.
- Commits en français, titre court qui résume les changements visibles, puis une liste de puces.
- **Ne jamais pousser une migration en prod** (`supabase db push --linked`) ni déployer (`deploy/web/deploy.sh`) sans accord explicite : ce sont les vraies données de l'utilisateur.

## Points d'attention
- Le mois affiché est le mois `pending` de `monthly_settlements`, pas le mois calendaire. La clôture se fait vers le 4 (carte à débit différé).
- Le mois d'une transaction (`transactions.month`, le mois de débit) est saisi. Il ne se déduit pas de `date`.
- Les mouvements (`salaire`, `transfert`, `transfert_epargne`, `retrait_epargne`) ne sont pas des dépenses. Seuls `depense` et `revenu` comptent.
- Invariant : solde du compte épargne = Σ `savings_projects.current_amount`.
- Écarts connus entre docs et code : spec §3 étape 1 parle encore d'un bouton « Rembourser » (supprimé par l'ADR 011) ; roadmap Lot 6 (widget) non coché alors que le widget existe.
