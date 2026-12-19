#!/usr/bin/env bash
# labo-lire-distant — labo-lire pour l'appli Claude, par une clé à commande forcée.
#
# labo-mcp (k3s-iac, outil labo_lire_hote) ouvre une connexion vers la console
# (:2222) avec sa clé ; authorized_keys force cette commande-ci, quoi que le
# client demande. Elle lit sur l'entrée les mots « hôte commande arguments… »,
# chacun terminé par un NUL, et les passe TELS QUELS à labo-lire : la même
# liste blanche, le même refus des secrets que pour une lecture dans la console,
# à un seul endroit. Rien n'est découpé ni interprété par un shell ici ; la
# commande voulue par le client ($SSH_ORIGINAL_COMMAND) est ignorée.
#
# Un mot réservé à la place de l'hôte : « conso-claude », la consommation de
# Claude (scripts/labo-conso-claude.py, outil claude_conso de l'appli). Ce ne
# sont pas les lectures d'un hôte, et labo-lire refuserait d'y toucher (le
# jeton OAuth) ; ce script-là le lit lui-même et n'en sort que des chiffres.
# Il prend ses mots tels quels et refuse ce qu'il ne connaît pas.
#
# Chaque appel laisse une ligne dans ~/logs/labo-lire-distant.log : ce que
# Claude a lu, et quand.
set -uo pipefail
LIRE="${LABO_LIRE:-$HOME/.local/bin/labo-lire}"   # remplaçable pour les tests
CONSO="${LABO_CONSO:-$HOME/.local/bin/labo-conso-claude}"
LOG="${LABO_LIRE_LOG:-$HOME/logs/labo-lire-distant.log}"

argv=()
while IFS= read -r -d '' mot; do
  argv+=("$mot")
done < <(head -c 4096)
# A last word without its NUL (or cut at 4096) would be dropped silently and
# change the command (« uname -a » read as « uname »): refuse instead.
[ -z "${mot:-}" ] && [ ${#argv[@]} -ge 2 ] && [ ${#argv[@]} -le 40 ] \
  || { echo "labo-lire-distant : refusé — attendu « hôte commande [arguments…] », séparés par NUL" >&2; exit 64; }

printf '%s %s\n' "$(date -Is)" "$(printf '%q ' "${argv[@]}")" >> "$LOG" 2>/dev/null
[ "${argv[0]}" = conso-claude ] && exec "$CONSO" "${argv[@]:1}"
exec "$LIRE" "${argv[@]}"
