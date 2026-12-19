# La nuit locale : qwen4 sur bob, OpenCode guidé

La session A de `docs-and-drawings.sh` réconcilie `labo/current-state.md` avec
les dépôts, disposition physique comprise (`physical-layout.md` en est devenu une
section le 2026-12-12 ; C, qui le réconciliait, est retirée). **Depuis le 2026-12-07, par défaut**
(`DIAGRAM_AUTHOR_PRIVATE=qwen` ramène l'hébergé), elles tournent sur **qwen4, en local** (Ollama de bob, 128k) : rien de privé ne sort
de la maison, et il n'y a **aucun repli hébergé**. Si bob ne répond pas, la session
saute, avec sa raison, et Kuma passe au rouge.

**L'écriture de A et C est COUPÉE depuis le 2026-12-08** (`NIGHT_WRITE=1` la rallume).
Au premier passage complet, A a écrit 7 corrections sur cp-1 de labo, et 4 étaient
fausses (annulées par `7c8f67b`) :
- la règle OpenVPN 1194 du WAN, lue « enabled » malgré `disabled: ""` ;
- des alias définis, pris pour des alias référencés ;
- des pipelines HA confondus avec des entrées de conversation ;
- Sysinternals Autologon remplacé par l'auto-logon de l'installation.

Ce sont toutes des phrases de sens que les gardes n'ont pas retenues. La nuit ne fait
donc que JUGER : chaque contradiction va à la file d'Opus, avec la raison « écriture
coupée ». On ne rallume l'écriture que quand une garde plus stricte bloque ces quatre
cas.

**B et D (les dessins publics du site) sont locaux aussi depuis le 2026-12-07.**
Ils passent par OpenCode sur le même qwen4 (`DIAGRAM_AUTHOR_PUBLIC=hosted` ramène
Qwen Code sur Model Studio). Ce ne sont pas des sessions guidées comme A et C :
l'agent a les outils `read`, `edit`, `grep` et `glob` d'OpenCode, plus seulement les
commandes shell que la tâche nomme (tout le reste du shell est refusé). Les portes
du pilote après la session restent les mêmes : le build, `scan-public.py` et la liste
des fichiers permis. La nuit n'appelle donc plus aucun modèle hébergé, et la clé
Model Studio n'est même plus lue.

Décidé par Ludo le 2026-12-07. Le plan complet (bancs, critères, migration) est dans
`labo`, à la section de la nuit.

## Les lettres

Chaque travail de nuit a une lettre, pour qu'on s'y réfère sans réexpliquer. Elles se
suivent dans l'ordre de leur création ; une lettre n'est jamais réutilisée, même
si le travail disparaît.

| Lettre | Travail | Où | Quand | Modèle | Kuma |
|---|---|---|---|---|---|
| A | réconciliation de `current-state.md`, disposition physique comprise | `docs-and-drawings.sh --letters A`, `night/session.sh` | 02:50 | qwen4, bob | 57 |
| B | le redessin de l'architecture du site | `docs-and-drawings.sh --letters BD` (`run_session_b`) | 03:05, avec D ; si les copies publiques ont bougé | local | 96 |
| C | ~~réconciliation de `physical-layout.md`~~ — **retirée le 2026-12-12** : le fichier est devenu une section de `current-state.md`, réconciliée par A | — | — | — | 97, supprimée le 2026-12-14 |
| D | le redessin des baies (disposition des racks) et la graine `fleet.json` | `docs-and-drawings.sh --letters BD` (`run_session_b`) | 03:05, dans le passage de B ; si la graine ou les copies publiques ont bougé | local | 98 |
| E | le communiqué de la flotte | `daily-bob-sync.sh` | tous les jours | modèle local (`ask-local.py`) | 67 |
| F | les questions suggérées de Bob | `daily-bob-sync.sh` | tous les jours | modèle local (`ask-local.py`) | 99 |
| G | les copies publiques, relues avant de partir | `public-copies.sh` | 02:30 | qwen4, bob | 91 |
| H | l'audit des copies publiques | `public-copies-audit.sh` | dimanche 10:00 | Opus | 92 |
| I | le récapitulatif quotidien des sessions Claude Code, pour `/casts/` | `console-snapshot.sh` | 23:00 | qwen4, bob | 83 |
| J | le résumé et le jugement des chats de claude.ai | `night-chats.sh` | 22:00 | qwen4, bob | 89 |
| K | le fil de Bob, digest hebdo de labodeludo.dev (PR vers `dev`) | `bob-thread.sh` | mardi 06:45 | Opus, sans shell | 94 |
| L | l'allure des dessins du site (PR vers `dev`) | `drawings-look.sh` | dimanche 07:55 | Opus, sans shell | 95 |

**Une alerte par lettre** (2026-12-12). Chaque lettre a sa sonde Kuma (colonne
de droite, nommée « <lettre> — <travail> ») et ses avis ntfy, titrés de sa lettre :
« B — Dessin de l'architecture du site : ÉCHEC » dit lequel a cassé sans ouvrir le
journal. A–D partagent un pilote (`docs-and-drawings.sh`) et E–F un autre
(`daily-bob-sync.sh`), mais chacun pousse une sonde par lettre : A garde la 57 et E
la 67 ; B, C, D et F lisent leur URL dans `~/.config/kuma-nuit-<b|c|d|f>-push` (état
impératif de la console, comme les autres) et retombent sur la 57 ou la 67 si le
fichier manque. Une ligne du résumé qui vaut pour deux lettres (la construction du
site pour B et D, le push vers `dev` pour E et F) compte pour les deux. Un pilote
qui meurt fait tomber toutes ses sondes et envoie UN avis (« A–D — chaîne de nuit :
MORTE »).

**Chaque lettre seule** (2026-12-12). A, B, C et D ne sont plus une chaîne : un
événement Cronicle par lettre, chacun avec sa clé à commande forcée
(`docs-and-drawings.sh --letters <L>`), donc chacun relançable sans les autres.
Le pilote reste le même script ; `--letters` (ou `NIGHT_LETTERS`) dit quelles
lettres ce passage fait, et sans argument il fait les quatre, comme avant.
Ce qui reste partagé, parce que ça doit l'être :
- **bob** : une lettre à la fois. llama-server n'a qu'une place ; deux lettres
  lancées ensemble attendent leur tour sur `tour.lock` (au plus
  `NIGHT_TURN_WAIT_MIN`, 300 min), d'où les horaires décalés de 5 min, qui
  donnent l'ordre A, C, D, B. La même lettre deux fois est refusée tout de suite
  (`run-<L>.lock`, code 0).
- **l'état de la nuit** (`nights/<nuit>.json`), écrit sous ce même tour ; la reprise
  marche donc par lettre.
- **`dev`** du site, où B et D poussent chacun leur commit (`push_rebase`).

Le reste est à chaque sélection : ce qui a bougé depuis SON dernier passage
(`last-heads-<lettres>`), son marqueur en vol, ses sondes, son dossier de journaux
(`~/.local/state/jobs/docs-and-drawings-lettres-<L>`). Les tableaux et le rappel
hebdomadaire vont avec A, la graine avec D, l'index de Bob avec B. B ne se réveille
plus pour une graine qui a changé : c'est le travail de D.

Pas de lettre, parce qu'ils n'écrivent ni ne jugent rien de nouveau : les sauvegardes,
la file de la nuit (`night-queue`), le banc d'essai des modèles, les vérifications de dérive.

## Les trois étages

« Vérifiée » veut dire : un verdict à jour, prouvé par un extrait qui existe encore. Ce qui coûte du
temps de modèle doit être ce qui CHANGE, pas la taille du document (730 lignes en août, 1 416 en
décembre : re-juger tout chaque nuit ne tiendra pas en 3 heures). `session.sh`, passe 1, par lot :

1. **Mécanique, sans modèle** (`tiers.py mechanical`). Un verdict déjà rendu par un modèle est
   renouvelé si l'affirmation n'a pas changé et s'il se revérifie :
   - « confirme » et « contredit » : CHAQUE extrait de sa preuve existe encore tel quel (et prouve
     toujours chaque valeur, pour un « confirme ») ; une contradiction renouvelée n'est pas
     rajoutée à la file d'Opus, elle y est déjà ;
   - « inverifiable » : l'empreinte de ce que les dépôts disent des mots rares de l'affirmation
     (fichiers qui les nomment, avec leur contenu) est la même qu'au verdict. Un fichier qui les
     nomme a changé, ou un nouveau les nomme : rejugée. Prudent exprès (un fichier voisin modifié
     suffit).

   Il repart vers un modèle si l'affirmation est touchée par le delta du soir, si son dernier
   jugement par un modèle a plus de `NIGHT_TTL_DAYS` (21), ou si une preuve a bougé. La mémoire
   vit dans `<état>/proofs-<lettre>.json`.
2. **Groupée** (`tiers.py grouped`, `casefile.py`). Le dossier du lot (les extraits des dépôts qui
   parlent de SES affirmations) d'abord, puis les affirmations, UN jet JSON. Seuls les « confirme »
   qui repassent les gardes de `night-mcp.py` sont gardés ; un « contredit » ou un « inverifiable »
   d'un seul jet n'est jamais un verdict (banc du 2026-12-11 : 1 vraie erreur sur 4 trouvée).
   Mesuré le 2026-12-12 sur 58 affirmations : 13 « confirme » acceptés, zéro faux ; sur la nuit
   complète de test, de 2 à 18 par lot de 40.
3. **La boucle avec outils** (OpenCode, inchangée) sur tout le reste du lot.

`NIGHT_TIERS=0` rend la boucle seule ; `NIGHT_GROUPED=0` coupe le seul étage 2. Une sélection imposée
(`recall.sh`) passe toujours par la boucle seule. La sortie de `session.sh` dit `mechanical=` (renouvelées
sans modèle) et `grouped=` (prouvées par l'étage 2).

## Pourquoi un harnais guidé, et pas un agent libre

Le banc des mensonges plantés du 2026-12-07 (qwen4, une section de `current-state.md`
à la fois) :

| Harnais | Ce qui s'est passé |
|---|---|
| Qwen Code, agent libre | 3 corrections sur 5, et **deux écritures fausses** |
| OpenCode et outil de preuve, agent libre | il a dérivé et n'a rien corrigé |
| OpenCode guidé, une **ligne** de tableau par affirmation | une ligne de 12 faits a été « confirmée » sur un seul ; le port planté est passé |
| OpenCode guidé, une **cellule** par affirmation, preuve de chaque valeur | **port corrigé** ; sens du tunnel **inversé** à la lecture ; `stateVersion` lu comme la version de NixOS (bloqué) |

D'où le partage :

- **la nuit n'écrit que les faits simples** (un port, une région, une version, une adresse,
  l'hôte d'une VM) qu'elle prouve par un extrait des dépôts ;
- **le reste va dans `labo/nuit/incertitudes.md`**, que **qwen4** (avec raisonnement)
  tranche chaque matin juste après B+D (`night-queue.sh`, 05:15, qui attend son tour).
  Depuis le 2026-12-15, toute la nuit finit avant 07:00.

## Les pièces

| Fichier | Rôle |
|---|---|
| `claims.py` | Découpe le document en affirmations : une phrase de prose, une **cellule** de tableau (puis une phrase, puis une proposition), une ligne de diagramme. Chaque affirmation est un extrait exact du document. |
| `hardware.py` | **Sans modèle, lecture seule.** Le mot des machines sur `labo/fleet.json` (depuis le 2026-12-12, backlog « Inventaire matériel vérifié ») : chaque hôte physique déclaré (`iacDeclared`, serveur, SBC ou instance, pas les VM) dit par `labo-lire` sa carte mère (`/sys/class/dmi/id`, ou `/proc/device-tree/model` pour un Pi), son architecture, son processeur, sa mémoire et ses disques (`lscpu`, `/proc/meminfo`, `lsblk`). Les onduleurs aussi : un appareil `ups` dont `hardware.nut` nomme l'hôte qui le lit par USB est interrogé par le NUT de cet hôte (`upsc`, en lecture), modèle et numéro de série comparés ; un onduleur que personne ne réclame est signalé, et proposé quand son modèle ne va qu'à un seul appareil. Comparé à `model`, à `spec` (arm64) et à l'objet privé `hardware` (qu'`emit-fleet.py` retire avant toute publication). N'écrit JAMAIS `fleet.json` : ce qui diverge ou n'est pas déclaré sort en proposition (`~/.local/state/nightly-diagram-sync/hardware-proposal.json`), qu'une personne relit et commite. Un hôte muet est « unverified », pas un échec. Étape `hardware` du pilote, après les tableaux, dans le passage de A ; sa propre sonde Kuma (`~/.config/kuma-hardware-push`), jamais l'échec d'une lettre. |
| `placement.py` | **Sans modèle, lecture seule.** Où sont les VM ce soir (depuis le 2026-12-13) : les VM bougent entre les quatre X11SRA (`vm-move`), donc `fleet.json` ne dit plus où elles roulent (`"movable": true`, sans `hostedBy` ; seules arcade1 et arcade2, tenues par leur carte, gardent un `hostedBy`). Demande `virsh list --all` à chaque `labo.vmHost` par `labo-lire`, écrit `~/.local/state/nightly-diagram-sync/vm-placement.json` ; une VM dont l'hôte est muet garde sa dernière place. `tables.py` en tire « VM, movable · on `<hôte>` », et l'émission de la graine (D) met l'hôte mesuré dans le `hostedBy` de la copie publique, pour que le dessin de la baie l'y range. Problèmes (une VM mobile définie nulle part, une définie sur deux hôtes, une VM épinglée hors de son hôte) : sur la sonde Kuma 100, avec ceux de `hardware.py`. Étape `placement` du pilote, avant les tableaux, dans le passage de A. N'écrit jamais `fleet.json`. |
| `tables.py` | **Sans modèle.** Régénère les tableaux de faits de `current-state.md` (chaque bloc `<!-- auto:<nom> -->` présent). `baie-murale`, `baie-roulante`, `hors-baie`, `hors-site` (depuis le 2026-12-12) : les appareils de la section « Physical layout », tout droit de `fleet.json` (son `location`), sans les VM ni les BMC ; les baies dans l'ordre d'empilement (`rackOrder`) avec l'onduleur, le reste par nom ; un appareil en baie sans ordre est signalé. `cronicle` : une ligne par événement de k3s-iac `cronicle/evenements/` (la source des événements depuis le 2026-12-11) : catégorie, horaire, où il roule (hôte joint par ssh, Job k3s, pod), l'événement enchaîné, la sonde Kuma de ses notes ; lu sans PyYAML dans la forme canonique qu'écrit `cronicle-iac.py`, et sans ces fichiers le tableau est gardé. `noeuds` : une ligne par nœud k3s, tel que le cluster le voit (`kubectl get nodes` : rôle, taints, étiquette `gpu`, adresse, architecture, version), où il vit selon `fleet.json` ; sans réponse du cluster, le tableau est gardé. `lan` : une ligne par réservation Kea de la LAN, sous son vrai nom, avec son adresse MAC (les pattes VLAN 50 des hôtes bi-résidents sont dans le tableau des hôtes). `bmc` : une ligne par appareil `bmc` de `fleet.json`, son adresse dans `ipmi.lab.example`, sa carte ; un nom du DNS sans BMC est signalé, pas ajouté. `hotes` : le tableau des hôtes de VLAN 10, entre `<!-- auto:hotes début -->` et `<!-- auto:hotes fin sha256=… -->` : VLAN 10 et IPv6 du DNS de pfSense, VLAN 50 de `labo.dualHomed` ou d'un bail DHCP, la machine et ses cartes de `fleet.json`, l'OS lu en direct (`labo-lire <hôte> nixos-version`). Une cellule qu'il ne peut pas établir (hôte éteint, hôte non NixOS) garde sa valeur. Étape `hotes` du pilote, avant A, un commit à elle. `claims.py` saute le bloc ; la CI de labo (`outils/verifier-blocs.py`) refuse une retouche à la main. Lit le YAML de pfsense-iac sans PyYAML (la nuit lance `python3 -I`) et refuse toute forme qu'il ne connaît pas. |
| `paths.py` | Les fichiers changés qui donnent leurs mots au **delta** de `selection.py`. Écarte README, tests, `flake.lock`, `.github/`, Renovate, et les diffs qui ne touchent qu'un tag d'image ou un commentaire, avec la raison dans `logs/chemins.err`. Rien n'est sauté : ces affirmations restent dans la rotation. |
| `selection.py` | Choisit les affirmations du soir : d'abord les **lignes modifiées** du document depuis la dernière passe (`@ligne:<a>-<b>`, au plus 150), puis le **delta** (celles qui nomment un hôte ou un fichier touché par les commits), puis la **rotation** à partir d'un curseur. Une nuit couvre environ un cinquième du document ; le tour complet compte comme le « passage complet » de jadis. |
| `night-mcp.py` | Les **seuls** outils du modèle (OpenCode n'a plus les siens) : `search`, `read`, `verdict`, `replace`. Toutes les gardes sont mécaniques (voir plus bas). |
| `triage.py` | Envoie en passe 2 les contradictions de fait simple ; envoie à la file les relations et tout ce qui n'a pas été écrit. |
| `session.sh` | Le pilote d'une session : vérifie que bob répond, puis passe 1 (verdicts, lots de 40, une session neuve par lot, budget `NIGHT_P1_MIN`), tri, passe 2 (une session par contradiction, budget `NIGHT_P2_MIN`), file. |

## Les gardes (chacune répond à une erreur du banc)

- `confirme` exige une preuve qui contient **chaque** valeur de l'affirmation (nombres,
  ports, versions, `noms`). Sinon, refusé, avec la liste de ce qui manque.
- `contredit` exige un extrait qui existe **tel quel** dans un fichier d'un dépôt.
- `remplacer` :
  - le texte remplacé doit être unique **dans les lignes de l'affirmation** ;
  - le même nombre de lignes et de cellules ;
  - un extrait existant qui contient les **valeurs nouvelles** ;
  - jamais un titre ni une ligne « Last verified/reconciled ».
- Une **relation** (*dials, listens, via, behind, →…*) n'est jamais écrite la nuit,
  même jugée fausse.
- Le pilote (`reconcile_doc`) ne commite que le document et `nuit/incertitudes.md`,
  ajoutés par leur nom.

## Réglages (environnement)

| Variable | Défaut | Effet |
|---|---|---|
| `NIGHT_BASEURL` | `http://bob.lab.example:11434/v1` | l'Ollama de bob |
| `NIGHT_MODEL` | `qwen4` | le modèle (alias de prod) |
| `NIGHT_BATCH_SIZE` | 40 | affirmations par session de passe 1 |
| `NIGHT_P1_MIN` | A 90, C 25 | minutes de passe 1 par session (`night_p1_min` du pilote) ; `NIGHT_P1_MIN_A` / `NIGHT_P1_MIN_C` pour une seule, `NIGHT_P1_MIN` pour les deux |
| `NIGHT_P2_MIN`, `NIGHT_P2_MAX` | 10, 15 | minutes et nombre de corrections en passe 2 |

Les traces d'une session (verdicts, journaux des outils, sorties d'OpenCode) sont gardées
sept jours dans `~/.local/state/nightly-diagram-sync/night/run-*`.

## État de la nuit et reprise

Le pilote tient `~/.local/state/nightly-diagram-sync/nights/<nuit>.json`. La nuit est la date UTC du
départ, et le fichier est gardé 30 jours. Pour chaque étape (A, C, seed, B), il note :
- le statut : `en-cours`, `fait`, `saute` ou `echec` ;
- la raison : les lignes du résumé écrites par l'étape ;
- l'heure de début et de fin, et le nombre d'essais.

Une relance la même nuit **saute les étapes `fait`** et refait le reste. Une étape restée
`en-cours` est celle où la nuit précédente est morte : la relance la nomme et la refait.

`NIGHT_RESUME=0` refait tout. `NIGHT_ID` change de nuit, ce qui sert aux tests.

## En ombre (`NIGHT_SHADOW=1`)

Pour les deux semaines de comparaison prévues au plan, le même script roule
**à côté** de la vraie nuit, avec `NIGHT_SHADOW=1` :
- seulement A et C, en local ; ni graine du parc, ni dessins ;
- son propre état (`~/.local/state/nightly-diagram-sync-shadow`) et sa propre sonde
  Kuma (`~/.config/kuma-diagram-sync-shadow-push`) ;
- il ne touche **jamais** cp-1 : chaque session pousse de force son commit sur
  `night-shadow-A` ou `night-shadow-C` (labo). La branche, coupée de cp-1, est
  exactement ce que la nuit locale aurait changé.

L'horaire doit éviter les autres usages de bob : les chats à 22:00, l'instantané à
23:00, le banc à 00:00 (qui arrête le modèle de l'hôte, au plus ~80 min), les copies
publiques à 02:30 et la vraie nuit de 02:50 à ~06:30 avec la file (avancée le
2026-12-15). 01:30 convient encore, s'il finit avant 02:30.

## Tests

- `scripts/tests/night-test.sh` : les gardes, hors ligne, sans modèle (en CI).
- `scripts/tests/docs-and-drawings-test.sh night night-down night-stray` : le côté
  pilote, avec un faux harnais.

**Budget de la nuit.** Passe 1 : A 90 minutes, C 25 (`night_p1_min` du pilote) ; la
passe 2 est coupée tant que `NIGHT_WRITE` vaut 0. B et D suivent, sur bob aussi, avec
au plus 20 minutes chacun (`LOCAL_WALL_MIN`) ; un vrai B prend de 5,5 à 7,5 min. Une
nuit ordinaire fait donc environ 2 h. L'événement Cronicle `emsjpfkmb01` est tué à
3 h (10 800 s, monté le 2026-12-11 avec A à 90 ; 7 200 s avant).

**Pas d'instantanés OpenCode** (`"snapshot": false`, dans les deux configurations).
OpenCode copie sinon le dossier de travail dans un dépôt git caché avant le premier
outil. Sur le site et ses `node_modules`, ça a pris 2,5 min et 10,8 Gio, et la console
(14 Gio) a tué la session. Sans les instantanés : 780 Mio.
