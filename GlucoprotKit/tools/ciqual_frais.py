# Extrait de la table Ciqual 2025 les aliments frais (légumes, tubercules, légumineuses,
# champignons, herbes fraîches, fruits crus) et écrit le JSON embarqué dans Gluciprote.
# Usage : python3 -I ciqual_frais.py <ciqual.xlsx> <sortie.json>
#
# Source : https://entrepot.recherche.data.gouv.fr/dataset.xhtml?persistentId=doi:10.57745/RDMHWY
# (fichier « Table Ciqual 2025_FR_2025_11_03.xlsx »). Sortie : GlucoprotKit/Sources/GlucoprotKit/ciqual-frais.json
import sys, json, re
import zipfile, xml.etree.ElementTree as ET
NS = {'m': 'http://schemas.openxmlformats.org/spreadsheetml/2006/main'}
def col_index(ref):
    letters = re.match(r'[A-Z]+', ref).group()
    n = 0
    for c in letters: n = n * 26 + ord(c) - 64
    return n - 1
def read_rows(path):
    z = zipfile.ZipFile(path)
    shared = []
    if 'xl/sharedStrings.xml' in z.namelist():
        for si in ET.fromstring(z.read('xl/sharedStrings.xml')).findall('m:si', NS):
            shared.append(''.join(t.text or '' for t in si.iter('{%s}t' % NS['m'])))
    sheet = sorted(n for n in z.namelist() if n.startswith('xl/worksheets/sheet'))[0]
    rows = []
    for row in ET.fromstring(z.read(sheet)).iter('{%s}row' % NS['m']):
        cells = {}
        for c in row.findall('m:c', NS):
            v = c.find('m:v', NS); t = c.get('t')
            if t == 'inlineStr':
                val = ''.join(x.text or '' for x in c.iter('{%s}t' % NS['m']))
            elif v is None: val = ''
            elif t == 's': val = shared[int(v.text)]
            else: val = v.text
            cells[col_index(c.get('r'))] = val
        rows.append([cells.get(i, '') for i in range(max(cells) + 1)] if cells else [])
    return rows


SOURCE = "ANSES, Table de composition nutritionnelle des aliments Ciqual 2025"
VERSION = "Ciqual 2025 (fichier du 3 novembre 2025)"
DOI = "doi:10.57745/RDMHWY"
LICENCE = "Licence Ouverte Etalab 2.0"
# Seuil « très riche en potassium » : 500 mg pour 100 g (l'app n'a pas de seuil chiffré),
# et toutes les légumineuses, comme la fiche « Le potassium » de la diététicienne.
POTASSIUM_RICHE = 500

# Produits transformés exclus (pommes de terre surtout) : ce catalogue ne garde que le frais.
TRANSFORMES = ["chips", "frites", "flocons", "dauphine", "duchesse", "croquette", "noisette",
               "potatoes", "rostis", "sarladaise", "préfrite", "tapioca", "farine", "jus ",
               "au sirop", "appertisée, non égouttée", "appertisé, non égoutté", "purée, cuisinée",
               "à base de flocons", "grenaille"]

def nombre(texte):
    """Valeur Ciqual → float. « traces » → 0, « < x » → x / 2, « - » ou vide → None."""
    t = (texte or "").strip().replace(",", ".")
    if t in ("", "-"):
        return None
    if t.lower() == "traces":
        return 0.0
    if t.startswith("<"):
        return round(float(t[1:].strip()) / 2, 3)
    return float(t)

def groupe(ligne):
    ssgrp, ssss = ligne[1], ligne[2]
    nom = ligne[7].lower()
    if ssss == "100601":
        return "herbe"
    if ssgrp == "0202":
        return "tubercule"
    if ssgrp == "0203":
        return "legumineuse"
    if ssss in ("020401", "020405", "020406"):
        return "fruit"
    if ssss in ("020101", "020102", "020104", "020105"):
        if nom.startswith("champignon"):
            return "champignon"
        # Tubercules rangés parmi les légumes de la Martinique (igname, patate douce…).
        if any(nom.startswith(t) for t in ["igname", "patate douce", "dachine", "kamanioc", "fruit à pain", "banane jaune", "banane plantain", "topinambour", "chou dur"]):
            return "tubercule"
        if nom.startswith("pois d'angole"):
            return "legumineuse"
        return "legume"
    return None

def nom_court(nom):
    """Nom lisible : sans parenthèses ni précisions de prélèvement, cuissons simplifiées."""
    n = re.sub(r"\s+", " ", nom).strip()
    outremer = ""
    m = re.search(r",? ?prélevée?s? à (la |La )?(Martinique|Réunion)", n)
    if m:
        outremer = " (" + m.group(2) + ")"
        n = n[:m.start()] + n[m.end():]
    n = re.sub(r"\s*\([^)]*\)", "", n)
    remplacements = [
        ("bouilli/cuit à l'eau", "cuit à l'eau"), ("bouillie/cuite à l'eau", "cuite à l'eau"),
        ("bouillis/cuits à l'eau", "cuits à l'eau"), ("bouillies/cuites à l'eau", "cuites à l'eau"),
        ("sauté/poêlé", "poêlé"), ("sautée/poêlée", "poêlée"), ("sautés/poêlés", "poêlés"), ("sautées/poêlées", "poêlées"),
        ("rôti/cuit au four", "au four"), ("rôtie/cuite au four", "au four"), ("rôtis/cuits au four", "au four"),
        ("rôties/cuites au four", "au four"), ("cuit à la vapeur", "vapeur"), ("cuite à la vapeur", "vapeur"),
        ("cuits à la vapeur", "vapeur"), ("cuites à la vapeur", "vapeur"),
    ]
    for a, b in remplacements:
        n = n.replace(a, b)
    n = re.sub(r"\s*,\s*", ", ", n).strip(" ,")
    n = n.replace("Ceriser,", "Cerise,")  # coquille de la table
    return n + outremer

def main(entree, sortie):
    lignes = read_rows(entree)
    aliments, ecartes = [], []
    for l in lignes[1:]:
        g = groupe(l)
        if g is None:
            continue
        nom = re.sub(r"\s+", " ", l[7]).strip()
        if any(t in nom.lower() for t in TRANSFORMES):
            ecartes.append((l[6], nom, "transformé"))
            continue
        glucides = nombre(l[16])
        if glucides is None:
            ecartes.append((l[6], nom, "glucides inconnus"))
            continue
        proteines = nombre(l[14]) if nombre(l[14]) is not None else nombre(l[15])
        lipides = nombre(l[17])
        fibres = nombre(l[26])
        kcal = nombre(l[10]) if nombre(l[10]) is not None else nombre(l[12])
        kcal_calcule = False
        if kcal is None and proteines is not None and lipides is not None:
            # Règlement UE 1169/2011 : 4 kcal/g de glucides et protéines, 9 de lipides, 2 de fibres.
            kcal = round(4 * glucides + 4 * proteines + 9 * lipides + 2 * (fibres or 0), 1)
            kcal_calcule = True
        # Sel : valeur exacte, sinon déduit du sodium (mg × 2,5 / 1000) ; un « < 2 g » de sel
        # pris tel quel donnerait 1 g pour un pamplemousse.
        sel = nombre(l[49]) if not l[49].strip().startswith("<") else None
        if sel is None and nombre(l[60]) is not None:
            sel = round(nombre(l[60]) * 2.5 / 1000, 4)
        if sel is None:
            sel = nombre(l[49])
        potassium = nombre(l[58])
        aliments.append({
            "code": int(l[6]),
            "nom": nom,
            "nomCourt": nom_court(nom),
            "groupe": g,
            "glucides": glucides,
            "sucres": nombre(l[18]),
            "fibres": fibres,
            "proteines": proteines if proteines is not None else 0,
            "lipides": lipides,
            "agSatures": nombre(l[31]),
            "sel": sel if sel is not None else 0,
            "kcal": kcal,
            "kcalCalcule": kcal_calcule or None,
            "potassium": potassium,
            "potassiumRiche": g == "legumineuse" or (potassium or 0) >= POTASSIUM_RICHE,
        })
    # Noms courts en double : on garde le nom Ciqual complet.
    from collections import Counter
    doublons = Counter(a["nomCourt"] for a in aliments)
    for a in aliments:
        if doublons[a["nomCourt"]] > 1:
            a["nomCourt"] = re.sub(r"\s+", " ", a["nom"])
    aliments.sort(key=lambda a: a["nomCourt"].lower())
    for a in aliments:
        for k in [k for k, v in a.items() if v is None]:
            del a[k]
    doc = {"source": SOURCE, "version": VERSION, "doi": DOI, "licence": LICENCE,
           "seuilPotassiumMg": POTASSIUM_RICHE, "aliments": aliments}
    with open(sortie, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False, separators=(",", ":"))
    from collections import Counter as C
    print(len(aliments), "aliments", dict(C(a["groupe"] for a in aliments)))
    print(len(ecartes), "écartés", dict(C(e[2] for e in ecartes)))
    for e in ecartes:
        print("  écarté", *e)

if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
