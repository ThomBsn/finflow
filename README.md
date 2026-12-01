# FinFlow

Gestion de budget mensuel perso. Client Flutter (Android + web), backend Supabase.
Docs : [spec métier](docs/spec-metier.md) · [modèle de données](docs/modele-donnees.md) · [roadmap](docs/roadmap.md) · [décisions](docs/decisions/).

Le projet se développe sur **macOS** et sur **Windows**. Les commandes ci-dessous marchent sur les deux
(sous Windows : PowerShell, ou Git Bash pour les scripts `.sh`), sauf quand une variante est indiquée.

## Mise en place d'une machine

Prérequis : Flutter, Docker Desktop lancé, CLI Supabase, Android SDK (`adb`), et Git Bash sous Windows.

- macOS : `brew install supabase/tap/supabase`, Flutter selon la doc officielle.
- Windows : `scoop bucket add supabase https://github.com/supabase/scoop-bucket.git; scoop install supabase`,
  Flutter (ajouter `flutter\bin` au PATH), et `%LOCALAPPDATA%\Android\Sdk\platform-tools` au PATH pour `adb`.

Fichiers non versionnés à recopier depuis l'autre machine (ou à recréer) :

| Fichier | Contenu |
|---|---|
| `env/local.json` | Supabase local : modèle `env/local.example.json`, clé de `supabase status` |
| `env/prod.json` | Supabase Cloud : URL + clé publishable |
| `android/key.properties` + `android/finflow.keystore` | clé de signature de l'APK (voir plus bas) |
| `~/.ssh/config` | alias `oracle` vers le VPS (déploiement web) |

Le fichier [.gitattributes](.gitattributes) impose des fins de ligne LF sur les deux OS.

## Démarrage local

```sh
supabase start                       # Postgres + Auth + Studio (http://127.0.0.1:54323)
cp env/local.example.json env/local.json   # puis coller PUBLISHABLE_KEY de `supabase status`
```

Web :

```sh
flutter run -d chrome --dart-define-from-file=env/local.json
```

Téléphone Android (USB) — le téléphone joint Supabase via le tunnel adb :

```sh
adb reverse tcp:54321 tcp:54321
flutter run --dart-define-from-file=env/local.json
```

Dans VS Code, la config de lancement « FinFlow (local) » passe déjà les variables.

## Production (Supabase Cloud)

Projet `ewesrsdeqiuimnvtmdrt` (« myfinance », région eu-central-1), lié au repo par `supabase link`
(à refaire une fois sur chaque machine : `supabase link --project-ref ewesrsdeqiuimnvtmdrt`).
La config client est dans `env/prod.json` (non versionné) : URL du projet + clé publishable
(`supabase projects api-keys --project-ref ewesrsdeqiuimnvtmdrt`).

Migrations : tester en local (`supabase test db`), puis pousser avec le mot de passe de la base,
rangé dans le coffre de l'OS.

macOS (trousseau ; une fois : `security add-generic-password -s finflow-supabase-db -a postgres -w`) :

```sh
PW=$(security find-generic-password -s finflow-supabase-db -a postgres -w)
supabase db push --linked --dry-run -p "$PW"   # vérifier la liste
supabase db push --linked -p "$PW"
```

Windows (PowerShell ; fichier chiffré par DPAPI, lisible seulement par ton compte Windows) :

```powershell
# une fois
Read-Host -AsSecureString 'Mot de passe de la base' | ConvertFrom-SecureString | Set-Content "$env:USERPROFILE\.finflow-db-password"

$PW = [Net.NetworkCredential]::new('', (Get-Content "$env:USERPROFILE\.finflow-db-password" | ConvertTo-SecureString)).Password
supabase db push --linked --dry-run -p $PW   # vérifier la liste
supabase db push --linked -p $PW
```

### APK pour le téléphone

```sh
flutter build apk --release --dart-define-from-file=env/prod.json
adb install -r build/app/outputs/flutter-apk/app-release.apk
```

Android refuse une mise à jour signée par une autre clé. Les deux machines doivent donc signer avec la
**même** clé : celle de debug du Mac, qui a signé l'app déjà installée. Si `android/key.properties`
existe, le build release l'utilise ; sinon, il prend la clé de debug de la machine (le Mac n'a donc rien à faire).
Sous Windows, recopier `~/.android/debug.keystore` du Mac vers `android/finflow.keystore`, puis créer
`android/key.properties` (ces deux fichiers sont ignorés par git) :

```properties
storeFile=finflow.keystore
storePassword=android
keyAlias=androiddebugkey
keyPassword=android
```

Le Supabase local ne sert plus qu'au développement : les vraies données sont dans le cloud.

## Version web (VPS, tailnet uniquement)

Servie par Caddy sur le VPS (`deploy/web/`), publiée par `tailscale serve` sur
https://oracle.tail7f1a74.ts.net — accessible seulement depuis un appareil connecté à Tailscale.

```sh
deploy/web/deploy.sh   # build web (env/prod.json) + envoi (rsync, ou tar via ssh sans rsync) + docker compose up
```

Sous Windows, le lancer depuis Git Bash : `bash deploy/web/deploy.sh`.
