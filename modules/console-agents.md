# Consignes communes de la console (Claude Code et OpenCode)

Ce fichier est installé par nixos-iac (`modules/console-agents.md`) : le
modifier là, jamais sur place, la prochaine activation l'écrase.

## Le matériel

`labo/fleet.json` est la source de l'inventaire matériel ; les machines n'en
sont que les témoins. Quand une pièce est ajoutée, retirée, remplacée ou
déplacée (disque, mémoire, carte, onduleur, machine entière, branchement sur
un onduleur), le changement se fait dans `fleet.json`, dans le même geste :

- le modèle public de l'appareil dans `model`, son onduleur dans `power`,
  sa place dans `location` et `rackOrder` ;
- le détail dans l'objet privé `hardware` (`cpu`, `cores`, `memory`,
  `disks` ; pour un onduleur `nut` = `hôte/nom NUT`, `model`, `serial` tels
  que l'onduleur les rapporte) ; emit-fleet le retire de la copie publique ;
- une carte graphique va aussi dans `labo.gpus` de l'hôte, dans nixos-iac.

Où roule une VM n'est PAS de l'inventaire : elles bougent entre les quatre
X11SRA (`vm-move`), et `fleet.json` les marque `"movable": true`, sans
`hostedBy`. La nuit mesure leur place (`scripts/night/placement.py`). Seule
une VM qui tient une carte de son hôte (arcade1, arcade2) a un `hostedBy`.

La nuit compare `fleet.json` aux machines (`scripts/night/hardware.py`,
sonde Kuma 100) et propose ce qui manque, mais n'écrit jamais `fleet.json` :
c'est à toi de le faire. Le récit (quand, pourquoi) va dans `history.md`.
