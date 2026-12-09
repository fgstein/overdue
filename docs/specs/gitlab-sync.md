# Spécification — Sujets synchronisés avec GitLab

Statut : **étape 1 livrée** (décisions en §13, notes de réalisation en §14) · Version cible : 1.4 / 2.0 · Dernière mise à jour : 09/12/2026

## 1. Objectif

Overdue répond à la question « **qu'est-ce que je fais aujourd'hui ?** ». GitLab répond à « **quels sont mes sujets
de fond ?** ». On ajoute à Overdue une notion de **Sujet**, qui est le miroir d'une issue GitLab, séparée des
**Actions**, qui sont les tâches actuelles d'Overdue. Une action peut être rattachée à un sujet ; elle est alors
signalée dans l'issue.

Principes :

- **Les dates ne vont pas dans GitLab.** Les échéances, la récurrence, les rappels, l'ordre du jour et les reports
  restent purement locaux. GitLab ne reçoit ni `due_date`, ni milestone, ni « weight ».
- **Le local d'abord.** L'interface ne parle jamais directement à GitLab : elle lit et écrit SQLite. La synchronisation
  se fait en arrière-plan, et l'app reste entièrement utilisable hors ligne.
- **L'état de synchronisation est toujours visible**, à la manière de OneNote.
- **La synchronisation est optionnelle.** Sans projet GitLab configuré, Overdue reste 100 % hors ligne, comme
  aujourd'hui. Elle s'active dès qu'on ajoute l'adresse d'un projet.

Plateformes : **Windows et Linux uniquement**. La version Android n'est plus maintenue ; elle n'aura pas la
synchro et son manifeste reste inchangé (sans permission `INTERNET`).

Hors périmètre (pour l'instant) : synchroniser les actions entre appareils, la modification des labels depuis
Overdue, le lien entre projets Overdue et projets
GitLab (les deux notions restent **indépendantes**), les webhooks.

## 2. Modèle

```
Projet GitLab configuré 1 ── N  Sujet (= issue)  1 ── N  Action (= tâche Overdue)
                                                       0..1
```

| | Sujet | Action |
|---|---|---|
| Source de vérité | GitLab (avec un cache local modifiable) | SQLite local |
| Champs synchronisés | titre, description, état ouvert/fermé (dans les deux sens) ; labels, auteur, assignés (lecture seule, GitLab → Overdue) | aucun ; seulement une note publiée dans l'issue (§6) |
| Dates | aucune | échéance, heure, récurrence, rappels… (inchangés) |
| Créé depuis | GitLab **ou** Overdue | Overdue |

- Une action a **0 ou 1** sujet. Un sujet a **0 à N** actions.
- **Terminer une action ne ferme pas l'issue.** Fermer le sujet est une action explicite à part (voir §5.3).
- **Une issue fermée dans GitLab** ferme le sujet. Les actions liées encore ouvertes **sont conservées** et prennent
  un badge « sujet fermé ».
- Chaque action liée est **publique**, c'est-à-dire publiée dans l'issue, ou **privée**, c'est-à-dire liée localement
  seulement. Ce choix se fait action par action. **Par défaut, une action liée est publique.**

## 3. Configuration

*Paramètres → GitLab* :

1. **Ajouter un projet** : on colle l'URL du projet (`https://gitlab.exemple.fr/groupe/sous-groupe/projet`).
   - Overdue en déduit l'instance (`https://gitlab.exemple.fr`) et le chemin du projet.
   - Si aucun jeton n'est enregistré pour cette instance, Overdue en demande un (voir §8).
   - Overdue vérifie ensuite l'accès : `GET /api/v4/user` (ce qui donne `username`, proposé comme valeur
     initiale de l'identifiant des notes, voir le point 5), puis
     `GET /api/v4/projects/:chemin-encodé`. En cas d'échec, l'ajout est refusé avec un message clair.
   - **La synchro est active dès le premier projet ajouté** : un import initial démarre aussitôt.
2. **La liste des projets** affiche, pour chacun : son chemin, son état de synchro, l'heure de la dernière synchro, et
   un bouton *Retirer*.
3. **Projet par défaut**, utilisé pour les sujets créés dans Overdue.
4. **Jeton** : *Remplacer*, *Supprimer* et sa date d'expiration (§8).
5. **Identifiant affiché dans les notes** (`@userid`) : pré-rempli avec le `username` du propriétaire du jeton,
   modifiable. La note reste signée par le propriétaire du jeton ; si l'identifiant désigne quelqu'un d'autre, cette
   personne est mentionnée (et notifiée) à la création de chaque note.
6. **Certificat d'autorité** de l'instance (§8.1).
7. **Intervalle de synchro** : 5 minutes par défaut.

**Retirer un projet** : ses sujets restent en local, marqués *détachés*, en lecture seule et plus synchronisés. Les
actions liées gardent leur lien. Réajouter le projet les rattache de nouveau.

**Retirer le dernier projet** : la synchro est désactivée, et l'indicateur affiche *Synchro désactivée*.

Pour l'instant, la configuration porte sur **une instance**. Le stockage des jetons est toutefois indexé par hôte, ce
qui permettra d'en gérer plusieurs plus tard sans migration.

## 4. Données (schéma v6)

Toutes les migrations sont additives, selon les règles de `lib/src/data/migrations.dart`.

```
gitlab_projects
  id                  PK
  host                text      -- "gitlab.exemple.fr"
  remote_id           int       -- id numérique du projet GitLab (stable même après un renommage)
  path                text      -- "groupe/projet" (affichage, mis à jour à chaque synchro)
  name, web_url       text
  detached            bool      -- projet retiré de la configuration
  pull_cursor         int?      -- updated_at (UTC ms) de l'issue la plus récente déjà reçue
  last_sync_at        int?
  last_error          text?
  created_at          int

topics
  id                  PK
  project_id          FK gitlab_projects
  remote_id           int?      -- id global de l'issue (null tant qu'elle n'existe pas sur GitLab)
  iid                 int?      -- numéro #42 dans le projet
  title, description  text
  state               int       -- ouvert / fermé
  labels              text      -- JSON ["bug","backend"], lecture seule
  web_url             text?
  author, assignees   text?     -- usernames (affichage)
  remote_updated_at   int?      -- updated_at GitLab connu lors de la dernière synchro
  base                text?     -- instantané JSON {title, description, state} au moment de la dernière
                                --  synchro réussie : sert de base à la fusion à trois versions (§7.4)
  dirty               int       -- masque des champs modifiés en local depuis cette base
  sync_state          int       -- synced / pending / error / conflict / deleted_remote / detached
  sync_error          text?
  conflict            text?     -- version locale mise de côté en cas de conflit sur la description
  created_at, updated_at, closed_at int

tasks  (+ colonnes)
  topic_id            FK topics, nullable, ON DELETE SET NULL
  topic_public        bool      -- publiée dans l'issue

topic_action_notes             -- une note GitLab par action publique
  task_id             PK, FK tasks (ON DELETE: conservé jusqu'à la synchro, voir §6)
  topic_id            FK topics
  uid                 text      -- identifiant stable, inscrit dans la note (marqueur §6)
  note_id             int?      -- null tant que la note n'est pas créée
  published_body      text?     -- dernier contenu envoyé (évite les PUT inutiles)
  state               int       -- à créer / à jour / à modifier / à supprimer / supprimée sur GitLab

sync_outbox                    -- modifications locales en attente d'envoi
  id                  PK
  kind                text      -- create_issue, update_issue, upsert_note, delete_note
  topic_id / task_id  int?
  attempts            int
  next_attempt_at     int
  last_error          text?
  created_at          int
```

- **L'outbox ne stocke pas de contenu** : il est toujours relu depuis `topics` ou `topic_action_notes` au moment de
  l'envoi. Plusieurs modifications successives se fusionnent donc naturellement en une seule entrée par entité et par
  type.
- **La recherche FTS5** s'étend aux sujets : titre, description, `#iid` et chemin du projet.
- **Le jeton n'est jamais stocké dans SQLite** (§8). Il n'apparaît donc ni dans les sauvegardes, ni dans les exports.

## 5. Interface

### 5.1 Onglet *Sujets*

Un nouvel onglet dans `home_shell`, raccourci `Ctrl+6`. Il n'apparaît que si au moins un projet est configuré.

- **La liste des sujets**, regroupés par projet. Chaque ligne affiche :
  - le titre ;
  - la provenance `groupe/projet#42`, cliquable pour ouvrir l'issue dans le navigateur ;
  - les labels ;
  - le nombre d'actions ouvertes et la date de la dernière action ;
  - un badge de synchro s'il y a lieu : ⏳ en attente, ✖ erreur, ⚠ conflit, 🗑 supprimé dans GitLab.
- **Filtres** :
  - ouverts (par défaut), fermés, tous ;
  - par projet ;
  - par label ;
  - « avec une action en cours » ou « sans action » ;
  - recherche.
- **Tri** : par dernière activité (par défaut), par numéro ou par titre.
- **Nouveau sujet** : titre, description en Markdown, projet (le projet par défaut est présélectionné). Le sujet
  existe tout de suite en local, avec le badge ⏳ jusqu'à la création de l'issue.

**Sujets fermés.** Toutes les issues sont importées, y compris les fermées. Les sujets fermés sont rangés comme les
tâches terminées : grisés, en bas de chaque groupe dans une section repliée « Fermés (N) », et masqués par le filtre
par défaut. La recherche les trouve.

**Les sujets n'apparaissent que dans cet onglet**, pas dans le backlog de l'agenda.

### 5.2 Fiche d'un sujet

Elle reprend les composants Markdown de l'éditeur de tâches.

- Le titre et la description sont modifiables ; les labels sont affichés en lecture seule. Toute modification met le sujet ⏳ en attente.
- *Fermer le sujet* / *Rouvrir*.
- *Ouvrir dans GitLab*.
- **Actions liées** : celles en cours d'abord, puis l'historique (faites ou annulées, avec leur date). Chacune affiche
  une icône 🌐 publique ou 🔒 privée.
- **Nouvelle action** : on réutilise la saisie rapide. La date par défaut est aujourd'hui, on peut aussi choisir le
  backlog.
- En cas de conflit (§7.4), un bandeau propose *Garder la version GitLab*, *Garder ma version* ou *Voir les deux*.

### 5.3 Intégration avec les actions

- **Éditeur de tâche** : un champ *Sujet* (sélecteur avec recherche), avec un interrupteur *Publier dans l'issue*.
- **Tuile de tâche** (agenda, backlog, overlay, kanban) : une puce `#42` cliquable qui ouvre la fiche du sujet. Si le
  sujet est fermé, la puce est barrée avec le badge « sujet fermé ».
- **Glisser un sujet** depuis l'onglet *Sujets* sur un jour de l'agenda ou du calendrier crée une action liée pour ce
  jour.
- **Menu d'une action liée** :
  - *Terminer + fermer le sujet* ;
  - *Terminer + suite demain* : c'est le follow-up existant, la nouvelle action reste liée au même sujet ;
  - *Détacher du sujet*.
- **Menu d'une action non liée** :
  - *Rattacher à un sujet…* ;
  - *Créer un sujet à partir de cette tâche* : le titre et la description sont repris, et l'action est liée au
    nouveau sujet.

## 6. Publication des actions dans l'issue (option A : une note par action)

Chaque action **publique** correspond à **une note** (un commentaire) dans l'issue. Overdue **modifie cette même note**
à chaque changement, au lieu d'en poster de nouvelles :

| État de l'action | Contenu de la note |
|---|---|
| Ouverte (tout statut non terminal) | `Action @userid : Relire la MR` |
| Terminée | `✔ Action @userid : Relire la MR — faite le 09/12/2026` |
| Annulée | `✖ Action @userid : ~~Relire la MR~~ — annulée` |
| Supprimée dans Overdue | identique à *Annulée* |
| Détachée du sujet, ou rendue privée | la note est **supprimée** (c'est Overdue qui l'a créée) |
| Renommée | le texte est mis à jour |

Règles :

- **Aucune date de planification ni aucun report n'est publié**, conformément au principe du §1. Seule la date de
  réalisation apparaît.
- **Chaque note porte un marqueur invisible** à la fin : `<!-- overdue:action:<uid> -->`. Il permet de retrouver ses
  notes après une restauration de sauvegarde ou une réinstallation, et d'éviter les doublons.
- **Une note supprimée par quelqu'un d'autre** dans GitLab (réponse 404 à la modification) n'est **pas recréée**.
  L'action passe à l'état « note supprimée sur GitLab ».
- **Tâche récurrente liée** : une seule note, `Action récurrente @userid : …`, sans suivi occurrence par occurrence.
  Elle passe à ✔ quand la tâche récurrente elle-même est terminée.
- **Les sous-tâches** d'une action liée ne sont pas publiées séparément.
- **Notifications** : seule la création d'une note notifie les participants de l'issue, pas ses modifications.
  `@userid` est l'identifiant configuré (§3) ; s'il s'agit du propriétaire du jeton, GitLab ne le notifie pas de ses
  propres actions.

## 7. Synchronisation

### 7.1 Qui synchronise, et quand

- **Desktop** : la synchro tourne dans le processus qui détient le verrou de fichier `sync`, que ce soit la fenêtre
  principale ou l'overlay, sur le même modèle que le verrou `notifier`. L'autre processus voit les résultats grâce au
  mécanisme `data_version` qui existe déjà.
- **Déclencheurs** :
  - au démarrage ;
  - au retour au premier plan ;
  - 3 secondes après une modification locale (debounce) ;
  - toutes les *N* minutes (5 par défaut) ;
  - sur *Synchroniser maintenant*.
- **Un cycle** = envoyer l'outbox (§7.3), puis récupérer les changements de chaque projet (§7.2). L'envoi passe en
  premier pour que nos propres modifications ne reviennent pas comme des « changements distants ».

### 7.2 Récupération (GitLab → Overdue)

```
GET /projects/:id/issues?scope=all&state=all&updated_after=<curseur - 60 s>
    &order_by=updated_at&sort=asc&per_page=100&page=N
```

- On pagine avec `page=N` (ou l'en-tête `x-next-page`). **Le premier import** se fait sans `updated_after`.
- Pour chaque issue reçue : si le sujet n'existe pas en local, on le crée. Sinon, on fusionne (§7.4).
- Le curseur avance seulement après un traitement réussi. La marge de 60 s compense les décalages d'horloge, et les
  doublons qu'elle provoque sont ignorés en comparant `updated_at`.
- **Les issues supprimées** n'apparaissent jamais dans `updated_after`. Deux mécanismes les détectent :
  - une réponse 404 lors d'un envoi ;
  - une réconciliation quotidienne, qui compare la liste des ids distants à la liste locale.
  
  Le sujet passe alors à *supprimé dans GitLab* : il est conservé en lecture seule, et les actions liées ne sont pas
  touchées.
- **Les issues déplacées** vers un autre projet (`moved_to_id`) : si le projet cible est configuré, le sujet le suit.
  Sinon, il est marqué *déplacé*, avec un lien vers la nouvelle issue.

### 7.3 Envoi (Overdue → GitLab)

| Entrée de l'outbox | Appel |
|---|---|
| `create_issue` | `POST /projects/:id/issues` (title, description) |
| `update_issue` | `PUT /projects/:id/issues/:iid` avec seulement les champs modifiés (`dirty`), et `state_event=close/reopen` pour l'état |
| `upsert_note` | `POST` ou `PUT /projects/:id/issues/:iid/notes[/:note_id]` |
| `delete_note` | `DELETE /projects/:id/issues/:iid/notes/:note_id` |

- **Ordre des envois** : un `upsert_note` attend que la création de l'issue correspondante ait réussi.
- **Réponses et réessais** :

  | Situation | Traitement |
  |---|---|
  | Réseau injoignable | Hors ligne : on réessaie au prochain cycle, sans compter de tentative |
  | Erreur 5xx | Nouvel essai avec un délai qui double à chaque fois (30 s → 1 min → … → 30 min maximum) |
  | 429 | On respecte `Retry-After` |
  | 401 | On suspend **toute** la synchro, avec l'état « Jeton invalide ou expiré » |
  | 403, 404, 422 | L'entrée passe en erreur, visible avec son message, et n'est réessayée qu'à la demande |

- **Contre les doublons à la création** : si la réponse à `create_issue` est perdue (coupure réseau), on cherche
  l'issue avant de réessayer (titre identique, créée par nous, dans les 10 dernières minutes). Pour les notes, le
  marqueur `uid` joue ce rôle.

### 7.4 Conflits (sujets uniquement)

Avant un `update_issue`, Overdue relit l'issue. Si son `updated_at` a changé depuis la dernière synchro (`base`), il
fusionne **champ par champ** en comparant trois versions : la base, la version locale et la version distante.

| Champ modifié… | Résultat |
|---|---|
| d'un seul côté | ce côté l'emporte |
| des deux côtés : titre, état | la modification la plus récente l'emporte |
| des deux côtés : description | **la version GitLab est conservée** ; la version locale va dans `conflict`, et le sujet prend le badge ⚠. L'utilisateur tranche depuis la fiche (§5.2). Aucun texte n'est perdu. |

Les actions ne peuvent pas être en conflit : elles sont locales, et leurs notes n'appartiennent qu'à Overdue.

### 7.5 Indicateur de synchronisation

Il est affiché en permanence dans la barre du haut de la fenêtre principale, et sous forme de pastille dans l'overlay.

| État | Icône | Texte au survol |
|---|---|---|
| Désactivée | (masqué) | — |
| Synchronisé | ✓ (nuage) | « Synchronisé — 14:32 » |
| En cours | ↻ animé | « Synchronisation… » |
| En attente | ⏳ + nombre | « 3 modifications en attente » |
| Hors ligne | ⚠ (nuage barré) | « Hors ligne — 3 modifications en attente — dernière synchro 11:02 » |
| Erreur | ✖ rouge | « Jeton invalide ou expiré » / « 2 erreurs » |

Un clic ouvre un **panneau de synchro** :
- l'état de chaque projet, avec l'heure de sa dernière synchro ;
- la liste des modifications en attente et des erreurs, chacune avec *Réessayer* ou *Abandonner la modification* ;
- le bouton *Synchroniser maintenant* ;
- un lien vers les paramètres.

Si le jeton expire dans moins de 7 jours, l'indicateur passe en avertissement.

## 8. Sécurité du jeton

- **Le type de jeton recommandé** est un **Personal Access Token** avec le scope `api`, nécessaire pour créer des
  issues et écrire des notes (`read_api` ne suffit pas), et **une date d'expiration**.
  - Les jetons de projet ou de groupe fonctionneraient aussi, mais les notes seraient alors signées par un
    utilisateur robot, et `@userid` désignerait ce robot. On les déconseille donc.
- **Le stockage** passe par le coffre sécurisé de l'OS, via `flutter_secure_storage` :

  | Plateforme | Coffre utilisé |
  |---|---|
  | Windows | Fichier chiffré avec DPAPI pour l'utilisateur Windows courant |
  | Linux | Secret Service (GNOME Keyring / KWallet), via libsecret |

  - La clé de stockage est `gitlab-token:<host>`.
  - **S'il n'y a pas de coffre disponible sous Linux** (pas de service Secret Service) : le jeton est gardé **en
    mémoire seulement**, et redemandé au démarrage suivant. Overdue ne l'écrit **jamais** en clair, et un message
    l'explique.
- **Le jeton n'apparaît jamais** dans SQLite, dans les paramètres, les sauvegardes, l'export d'activité, les fichiers
  de commande entre processus ou les journaux. Dans les paramètres, il est affiché masqué (`glpat-••••a1b2`).
- **L'overlay** relit le jeton dans le coffre : il ne passe pas par un fichier de commande.
- **HTTPS obligatoire**, sans possibilité de désactiver la vérification TLS. Le jeton n'est envoyé qu'à l'hôte
  configuré, dans l'en-tête `PRIVATE-TOKEN`, et les redirections vers un autre hôte sont refusées.
- **La date d'expiration** est lue via `GET /personal_access_tokens/self`. Un avertissement apparaît 7 jours avant.
- *Supprimer le jeton* efface l'entrée du coffre et suspend la synchro.

### 8.1 Certificats (instance avec une autorité interne)

- **Confiance de base** : les autorités du système (magasin Windows, `/etc/ssl/certs` sous Linux). Si l'AC interne y
  est déjà installée, il n'y a rien à faire.
- **Import d'une AC** : *Paramètres → GitLab → Certificat d'autorité → Importer…* accepte un fichier PEM ou DER (AC
  racine ou intermédiaire, ou la chaîne complète). Avant d'enregistrer, Overdue affiche le sujet, l'émetteur, la date
  d'expiration et l'empreinte SHA-256, à confirmer.
  - Le certificat est copié dans le dossier de données (`certs/<host>.pem`). Ce n'est pas un secret : il peut figurer
    dans les sauvegardes.
  - Il est ajouté aux autorités du système, sans les remplacer (`SecurityContext(withTrustedRoots: true)` puis
    `setTrustedCertificatesBytes`), et uniquement pour les connexions vers cet hôte.
  - Un serveur avec un certificat auto-signé se gère de la même façon, en important ce certificat.
- **Échec TLS** : l'indicateur passe en erreur « Certificat du serveur non reconnu », avec un bouton *Importer le
  certificat d'autorité…*. Overdue ne propose jamais d'ignorer l'erreur, et ne télécharge jamais le certificat
  automatiquement depuis le serveur.
- **Expiration** : un avertissement apparaît 30 jours avant l'expiration du certificat importé.
- **Hors périmètre** : l'authentification par certificat client (mTLS).

## 9. Impact sur le principe « 100 % hors ligne »

- **Le code réseau** est confiné dans un seul module (`lib/src/sync/gitlab/`), avec `dart:io HttpClient`, donc sans
  dépendance HTTP supplémentaire. Il n'est instancié **que si au moins un projet est configuré**.
- **`test/privacy_test.dart` est réécrit** : il vérifie qu'aucun fichier en dehors de `lib/src/sync/gitlab/`
  n'utilise d'API réseau, et qu'aucune requête n'est faite sans projet configuré. Les interdictions sur l'analytics,
  le crash reporting, etc. sont conservées.
- **Android** : non concerné. Le module de synchro n'est pas démarré sur Android, et le manifeste comme son test
  restent inchangés.
- **Le README** est mis à jour : « hors ligne par défaut, synchro GitLab optionnelle ; aucune autre requête réseau ».
- **Nouvelle dépendance** : `flutter_secure_storage`.

## 10. Sauvegardes et restauration

- La sauvegarde contient les sujets et l'état de synchro, mais pas le jeton.
- **Après une restauration**, l'état de synchro peut être obsolète. On procède ainsi :
  1. On remet les curseurs à zéro et on fait une récupération complète.
  2. On rapproche les sujets par `remote_id`.
  3. Les entrées `create_issue` qui n'ont pas abouti sont vérifiées avant d'être envoyées (§7.3).
  4. Les notes sont retrouvées grâce à leur marqueur `uid`.

## 11. Architecture du code

```
lib/src/sync/
  gitlab/gitlab_client.dart     HTTP brut : auth, pagination, erreurs typées (seul fichier réseau)
  gitlab/gitlab_models.dart     DTO issue, note, user, project
  token_store.dart              interface + implémentation flutter_secure_storage + repli en mémoire
  sync_engine.dart              un cycle : envoi de l'outbox, récupération, fusion (pur, testable avec un faux client)
  topic_merge.dart              fusion à trois versions (pure)
  action_note.dart              rendu du texte des notes (pur)
  sync_host.dart                verrou `sync`, planification, état exposé à l'interface (ValueNotifier)
lib/src/data/topic_repository.dart
lib/src/ui/topics/              onglet, fiche, sélecteur de sujet
lib/src/ui/widgets/sync_indicator.dart
```

- **Le dépôt** (`TaskRepository`, `TopicRepository`) écrit dans l'outbox **dans la même transaction** que la
  modification. Aucune modification ne peut donc échapper à la synchro.
- **Tests** : un faux serveur GitLab en mémoire, derrière l'interface du client, couvre :
  - l'import ;
  - la pagination ;
  - les conflits ;
  - les erreurs (401, 404, 429, coupure réseau) ;
  - les doublons ;
  - la restauration ;
  - le cycle de vie complet des notes.

## 12. Découpage en étapes

| Étape | Contenu | Livrable |
|---|---|---|
| 1. Fondations | Paramètres GitLab, coffre du jeton, client HTTP, vérification du projet, réécriture du test de confidentialité, indicateur (squelette) | On ajoute un projet et l'indicateur affiche ✓ |
| 2. Sujets en lecture | Schéma v6, import et récupération incrémentale, onglet *Sujets*, fiche en lecture seule, lien action → sujet (local), puce `#42` | Les issues apparaissent dans Overdue |
| 3. Sujets en écriture | Outbox, création, modification, fermeture depuis Overdue, conflits, panneau de synchro | Synchro des sujets dans les deux sens |
| 4. Actions publiées | Notes (§6), public/privé, menus *Terminer + fermer*, *Créer un sujet à partir de la tâche*, glisser un sujet sur un jour | Le plan complet de cette spec |
| 5. Robustesse | Issues supprimées ou déplacées, restauration, expiration du jeton | — |

## 13. Décisions

| Sujet | Décision |
|---|---|
| Publication des actions | Option A : une note par action, modifiée en place |
| Visibilité par défaut d'une action liée | Publique (privée au choix, action par action) |
| Sujets sans action | Uniquement dans l'onglet *Sujets* |
| Issues fermées | Toutes importées, rangées comme des tâches fermées |
| Labels | Affichés seulement (lecture seule) |
| Format de la note | `Action @userid : …`, avec `userid` configurable |
| Issues fermées dans GitLab avec des actions ouvertes | Actions conservées, avec un badge |
| Projets Overdue / projets GitLab | Indépendants |
| Instance | Auto-hébergée, jeton personnel, AC interne gérée (§8.1) |
| Activation | Dès qu'un projet est configuré |
| Plateformes | Windows et Linux ; Android non maintenu, sans synchro |

## 14. Notes de réalisation

### Étape 1 (livrée)

- **Code** : `lib/src/sync/` (`gitlab/gitlab_client.dart` est le seul fichier réseau, `gitlab/project_url.dart`,
  `certificates.dart`, `token_store.dart`, `sync_service.dart`), `lib/src/data/gitlab_repository.dart`,
  `lib/src/ui/settings/gitlab_settings_page.dart`, `lib/src/ui/widgets/sync_indicator.dart`. Schéma v6 : table
  `gitlab_projects`.
- **L'interface est en anglais**, comme le reste de l'app. Le format des notes (`Action @userid : …`) reste celui
  décidé.
- **Un cycle de l'étape 1** vérifie le jeton (`/user`, `/personal_access_tokens/self`) et rafraîchit chaque projet
  (renommage, accès perdu). Les sujets arrivent à l'étape 2.
- **Verrou** : chaque cycle prend le verrou de fichier `ipc/sync.lock`. La fenêtre principale et l'overlay ont
  chacun leur minuterie, et le résultat est stocké dans la base, donc les deux affichent le même état.
- **Proxy** : les variables d'environnement `https_proxy` / `no_proxy` sont respectées.
- **Certificats** : le message d'erreur TLS nomme le certificat présenté par le serveur et son émetteur, pour savoir
  quelle autorité importer.
- **Vérifié sur la build Linux** face à un faux serveur GitLab HTTPS local : erreur de certificat, import de
  l'autorité, ajout du projet, jeton dans GNOME Keyring (absent en clair du disque) et conservé après redémarrage,
  passage hors ligne, jeton manquant.
