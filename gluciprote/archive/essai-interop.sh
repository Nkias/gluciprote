#!/bin/zsh
# Interopérabilité Swift et Python dans les deux sens, avec une clé et des données fictives.
#
# Usage : essai-interop.sh <python qui a la bibliothèque « cryptography »> [options de swift test]
# Exemple :
#   zsh gluciprote/archive/essai-interop.sh "$PWD/.venv/bin/python"
set -euo pipefail
racine=${0:a:h:h:h}
# Chemin absolu sans suivre les liens : l'interpréteur d'un environnement virtuel doit rester le sien.
python=${1:a}
shift
dossier=$(mktemp -d -t gpar-interop)
lecteur="$racine/gluciprote/archive/lire-archive.py"
echo "Dossier d'essai : $dossier"

echo "1. Python écrit une suite de 4 lots fictifs"
"$python" -I -B "$racine/gluciprote/archive/tests/fabriquer_lot_fictif.py" "$dossier/python" 4

echo "2. Swift contrôle et relit la suite écrite par Python, puis écrit la sienne"
journal="$dossier/swift-test.txt"
if ! ( cd "$racine/GlucoprotKit/GlucoprotArchive" && GPAR_INTEROP_DIR="$dossier" swift test "$@" --filter InteropTests ) > "$journal" 2>&1; then
    grep -E "error|failed" "$journal" || true
    echo "ÉCHEC : les essais Swift ne passent pas"
    exit 1
fi
grep -E "Test Case .*(passed|failed|skipped)|Executed" "$journal"
if ! grep -q "testLiveExchangeWithPython\]' passed" "$journal"; then
    echo "ÉCHEC : l'échange réel n'a pas été exécuté"
    exit 1
fi

echo "3. Python contrôle la suite écrite par Swift, sans clé"
"$python" -I -B "$lecteur" verifier "$dossier/swift"

echo "4. Python restaure la suite écrite par Swift (code fictif sur l'entrée standard) et compare chaque lot"
"$python" -I -B "$lecteur" restaurer "$dossier/swift" --sortie "$dossier/restaure.json" < "$dossier/code-fictif.txt"
"$python" -I -B - "$dossier" <<'PY'
import json
import os
import sys

dossier = sys.argv[1]
with open(os.path.join(dossier, "restaure.json"), encoding="utf-8") as fichier:
    lots = json.load(fichier)["lots"]
assert [lot["rang"] for lot in lots] == [1, 2, 3], [lot["rang"] for lot in lots]
total = 0
for lot in lots:
    with open(os.path.join(dossier, "swift", f"attendu-{lot['rang']}.json"), encoding="utf-8") as fichier:
        attendu = json.load(fichier)
    assert lot["contenu"] == attendu, f"le lot {lot['rang']} diffère"
    total += len(attendu["events"])
print(f"Contenu identique pour {len(lots)} lots et {total} enregistrements")
PY

echo "5. Python déchiffre un lot écrit par Swift : mêmes octets clairs que ceux de Swift"
lots=("$dossier"/swift/gp-00000002-*.gpar)
"$python" -I -B "$lecteur" lire "$lots[1]" --sortie "$dossier/lot-2.json" < "$dossier/code-fictif.txt"
cmp "$dossier/lot-2.json" "$dossier/swift/attendu-2.json"
echo "RÉUSSI : interopérabilité Swift et Python dans les deux sens ($(wc -c < "$dossier/lot-2.json" | tr -d ' ') octets identiques pour le lot 2)"
