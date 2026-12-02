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
- RPC appelées par le client : `close_month` / `preview_close_month`, `rebalance_from_safety_fund`, `save_to_savings`, `withdraw_from_savings`, `create_savings_project`, `adjust_savings_project`, `complete_onboarding`.
- Fonctions internes du schéma `private` (inaccessibles au client) : `distribute_savings` et `credit_project` (appelées par la clôture et les versements), `generate_subscription_charges` (pg_cron quotidien, **tous les utilisateurs**).
- Vue centrale : `current_month_summary` (soldes, épargne prévue). Elle alimente le Dashboard et le widget Android.
- **Deux contrats** : `preview_close_month` donne exactement le résultat de `close_month` (les tests comparent les deux), et l'épargne prévue est ce que la clôture virera.

### Pièges SQL rencontrés
- `close_month`, `current_month_summary`, `settlement_flows`, `budget_status_current_month` sont redéfinies dans plusieurs migrations : pour les modifier, repartir de leur **dernière** définition (la migration la plus récente qui les contient).
- `create or replace view` ne peut ni retirer ni renommer une colonne (seulement en ajouter à la fin) : il faut `drop view` puis `create view`. `preview_close_month` dépend du type de ligne de `current_month_summary` : la supprimer et la recréer avec la vue, sans oublier les `grant`.
- Une nouvelle valeur d'enum (`alter type … add value`) va dans une migration à part : elle n'est utilisable qu'une fois la transaction validée.
- Tests pgTAP : `private.generate_subscription_charges` traite tous les utilisateurs, donc filtrer chaque comptage et chaque `update` sur les utilisateurs de test. Un `id` récupéré sous un autre utilisateur est masqué par la RLS : le lire (`set_config`) avant de changer d'utilisateur.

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

**Données réelles : uniquement dans Supabase Cloud.** La base locale ne contient aucune copie (la stack locale a été supprimée le 2026-11-09) : `supabase start` crée une base vide à partir des migrations et retélécharge environ 15 Go d'images au premier lancement. Une fois les tests faits, `supabase stop --no-backup` libère la place.
- `$PW` : mot de passe de la base, lu dans le trousseau macOS ou le fichier DPAPI sous Windows (voir README), jamais affiché.
- **Migration qui transforme des données** : sauvegarder la prod d'abord (`supabase db dump --linked --data-only -p "$PW" -f <fichier hors du dépôt>`), simuler la conversion sur un utilisateur de test dans une transaction annulée en local, puis `supabase db push --linked --dry-run -p "$PW"`, relire la liste, et pousser dans une commande séparée.
- **Lire la prod** : `supabase db query --linked` échoue (rôle temporaire `cli_login_postgres`, erreur 42501). Passer par un client Postgres (psql, ou psycopg dans un venv temporaire) sur l'URL du pooler (`supabase/.temp/pooler-url`), avec le mot de passe de la base et `default_transaction_read_only=on`.
- **Toute écriture sur les données de l'utilisateur** (correction, suppression) demande son accord explicite et se fait dans une transaction, en vérifiant l'invariant épargne = Σ projets avant de valider.

**Deux machines : macOS et Windows.** Tout doit marcher sur les deux.
- Pas de commande propre à un OS dans les scripts ou la doc sans sa variante pour l'autre (exemple dans le README : mot de passe de la base dans le trousseau macOS / fichier DPAPI sous Windows).
- Les scripts `.sh` doivent tourner sous Git Bash (pas de `rsync` sous Windows, d'où le repli tar + ssh dans `deploy.sh`).
- Les fins de ligne sont LF partout ([.gitattributes](.gitattributes)).
- L'APK release est signé par `android/key.properties` s'il existe : une même clé sur les deux machines, sinon Android refuse la mise à jour.
- Les fichiers non versionnés à recopier d'une machine à l'autre sont listés dans le README.
- Avant de lancer une commande, vérifier que l'outil est installé (`flutter`, `supabase`, `adb`) et que `env/*.json` existe. Ne pas présumer que les tests ont tourné.
- `adb` n'est pas forcément dans le PATH (Mac : `~/Library/Android/sdk/platform-tools/adb`). Après un redémarrage du démon, le téléphone apparaît `unauthorized` tant que l'utilisateur n'a pas accepté le débogage USB sur l'écran.

## Façon de travailler (d'après l'historique)
- Une évolution métier touche en général, dans un même commit : la migration SQL, un test pgTAP, `models.dart`, `repository.dart`, les providers, l'UI, et **les docs** (spec-metier, modele-donnees, et un ADR si une règle change). Garder la spec à jour : elle doit décrire le comportement réel.
- Pour un changement de règle, écrire un nouvel ADR (`NNN-titre.md`, daté) et marquer en tête de l'ancien qu'il est révisé ou remplacé.
- Écrire les tests SQL d'abord pour la logique de soldes.
- Commits en français, titre court qui résume les changements visibles, puis une liste de puces. Commits directement sur `main` (pas de branche ni de PR).
- L'utilisateur teste chaque évolution sur son téléphone (APK release, `flutter build apk --release --dart-define-from-file=env/prod.json` puis `adb install -r`) avant de demander le commit et le push.
- **Ne jamais pousser une migration en prod** (`supabase db push --linked`) ni déployer (`deploy/web/deploy.sh`) sans accord explicite : ce sont les vraies données de l'utilisateur.

## Points d'attention
- Le mois affiché est le mois `pending` de `monthly_settlements`, pas le mois calendaire. La clôture se fait vers le 4 (carte à débit différé).
- Le mois d'une transaction (`transactions.month`, le mois de débit) est saisi, prérempli avec le mois en cours. Il ne se déduit pas de `date`. La clôture de M ne règle que les transactions de mois de débit **= M**.
- Les mouvements (`salaire`, `transfert`, `transfert_epargne`, `retrait_epargne`) ne sont pas des dépenses. Seuls `depense` et `revenu` comptent.
- Un revenu est toujours crédité sur le courant à la saisie (`immediate`), comme une dépense en débit immédiat ; la clôture les compte dans le mois sans les repasser sur le courant.
- L'étalement (`installment_plans`) ne concerne que le budget : la dépense est déduite en entier à la clôture.
- Hors budget : exclu des budgets, déduit à la clôture, sauf la part financée par un projet (`funded_by_project_id`, ADR 011), que le projet rembourse à la clôture dans la limite de ce qu'il contient.
- Invariant : solde du compte épargne = Σ `savings_projects.current_amount`.
