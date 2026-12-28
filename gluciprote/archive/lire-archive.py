#!/usr/bin/env python3
"""Lecteur indépendant des archives Gluciprote (format GPAR, version 1).

Il fonctionne hors ligne, sans Gluciprote, sans compte en ligne et sans trousseau Apple.
Seule dépendance : la bibliothèque « cryptography » (AES-256-GCM), et seulement pour déchiffrer.

    lire-archive.py entete <lot.gpar>
        affiche l'en-tête d'un lot, sans clé
    lire-archive.py verifier <dossier de lots> [--manifeste <etat.json ou recus-mac.json>]
        contrôle sans clé : chaque en-tête, les rangs de 1 à N sans trou ni doublon, l'empreinte de chaque lot précédent ;
        le manifeste couvre en plus le dernier lot et la disparition des derniers lots
    lire-archive.py lire <lot.gpar> --sortie <fichier.json>
        authentifie puis déchiffre un seul lot
    lire-archive.py restaurer <dossier de lots> --sortie <fichier.json> [--manifeste <fichier>]
        contrôle toute la suite, authentifie chaque lot, puis écrit tous les enregistrements dans l'ordre

Le code de récupération est demandé sans affichage (ou lu sur l'entrée standard, un code par ligne quand plusieurs
clés ont servi). Il n'est jamais accepté en argument, jamais affiché et jamais écrit dans un fichier ou un journal.
Aucun fichier clair n'est créé tant que tout ce qui est demandé n'a pas été authentifié. Le fichier de sortie ne doit
pas exister : il est créé lisible par son seul propriétaire, et un fichier existant n'est jamais remplacé.
"""
import base64
import datetime
import getpass
import hashlib
import json
import os
import struct
import sys
import warnings
import zlib

MAGIQUE = b"GPAR"
VERSION = 1
DEFLATE = 1
FIXE = 105  # longueur de l'en-tête avant le nom de source
NONCE = 12
ETIQUETTE = 16
MAXIMUM = 64 * 1024 * 1024
BORNE = 1 << 53
ZERO = bytes(32)
A_LA_DEMANDE = 0x40000000  # SF_DATALESS : fichier d'un service en ligne dont le contenu n'est pas sur le disque

USAGE = __doc__.split("\n\n", 2)[2]


class Refus(Exception):
    """Refus clair, à afficher tel quel. Ne contient jamais ni code ni clé."""


class CleAbsente(Refus):
    pass


class Usage(Exception):
    pass


class Entete:
    __slots__ = ("cle", "lot", "rang", "precedent", "creation_ms", "longueur_claire", "source", "nonce", "longueur")


def identifiant_de_cle(cle):
    """16 premiers octets de SHA-256(« GPAR key id » puis la clé) : désigne la clé sans la révéler."""
    return hashlib.sha256(b"GPAR key id" + cle).digest()[:16]


def cle_du_code(code):
    """« GPK1 » puis 64 caractères en base32 : 4 octets d'identifiant de clé, la clé (32), un contrôle (4)."""
    incorrect = Refus("Code de récupération incorrect : vérifie la saisie.")
    texte = "".join(code.split()).upper()
    if not texte.startswith("GPK1") or len(texte) != 68:
        raise incorrect
    try:
        charge = base64.b32decode(texte[4:])
    except ValueError:
        raise incorrect from None
    if len(charge) != 40 or hashlib.sha256(charge[:36]).digest()[:4] != charge[36:]:
        raise incorrect
    cle = charge[4:36]
    if identifiant_de_cle(cle)[:4] != charge[:4]:
        raise incorrect
    return cle


def lire_entete(lot):
    """Lit l'en-tête sans clé. Entiers en gros-boutiste. Il n'est prouvé authentique qu'après `ouvrir`.

    0 « GPAR » ; 4 version ; 5 compression ; 6 réservé (2) ; 8 identifiant de clé (16) ; 24 identifiant du lot (16) ;
    40 rang (8) ; 48 SHA-256 du lot précédent (32) ; 80 date de création en ms (8) ; 88 longueur du clair (8) ;
    96 longueur du texte chiffré (8) ; 104 longueur n du nom de source ; 105 nom ; 105+n nonce (12) ; puis le texte
    chiffré et l'étiquette (16). Les données associées sont tous les octets avant le texte chiffré.
    """
    if len(lot) < 5 or lot[:4] != MAGIQUE:
        raise Refus("Ce fichier n'est pas un lot Gluciprote.")
    if lot[4] != VERSION:
        raise Refus(f"Version de format inconnue ({lot[4]}). Une version plus récente du lecteur est nécessaire.")
    if len(lot) < FIXE + 1 + NONCE + ETIQUETTE:
        raise Refus("Le fichier est tronqué.")
    if lot[5] != DEFLATE or lot[6] != 0 or lot[7] != 0:
        raise Refus("Compression ou champ réservé inconnu.")
    rang, = struct.unpack(">Q", lot[40:48])
    precedent = lot[48:80]
    creation, clair, chiffre = struct.unpack(">QQQ", lot[80:104])
    n = lot[104]
    longueur = FIXE + n + NONCE
    if not 1 <= rang <= BORNE or (rang == 1) != (precedent == ZERO):
        raise Refus("Rang ou empreinte du lot précédent incohérents.")
    if creation > BORNE:
        raise Refus("Date de création incohérente.")
    if (not 1 <= n <= 32 or not 0 < clair <= MAXIMUM or not 0 < chiffre <= MAXIMUM + 65536
            or len(lot) != longueur + chiffre + ETIQUETTE):
        raise Refus("Longueur incohérente : le fichier est tronqué ou modifié.")
    source = lot[FIXE:FIXE + n]
    if not all(97 <= c <= 122 or 48 <= c <= 57 or c == 46 for c in source):
        raise Refus("Nom de source refusé.")
    entete = Entete()
    entete.cle = lot[8:24]
    entete.lot = lot[24:40]
    entete.rang = rang
    entete.precedent = precedent
    entete.creation_ms = creation
    entete.longueur_claire = clair
    entete.source = source.decode("ascii")
    entete.nonce = lot[longueur - NONCE:longueur]
    entete.longueur = longueur
    return entete


def ouvrir(lot, cles):
    """Authentifie, puis déchiffre et décompresse. `cles` : identifiant de clé vers clé.

    Rien n'est rendu si un seul octet du lot a changé. La décompression est bornée à la longueur annoncée.
    """
    entete = lire_entete(lot)
    cle = cles.get(entete.cle)
    if cle is None:
        raise CleAbsente("Aucun des codes fournis n'est celui de ce lot.")
    try:
        from cryptography.exceptions import InvalidTag
        from cryptography.hazmat.primitives.ciphers.aead import AESGCM
    except ImportError:
        raise Refus("La bibliothèque « cryptography » est nécessaire pour déchiffrer : python3 -m pip install cryptography") from None
    try:
        comprime = AESGCM(cle).decrypt(entete.nonce, lot[entete.longueur:], lot[:entete.longueur])
    except InvalidTag:
        raise Refus("Le lot ne passe pas le contrôle d'authenticité : le code est faux ou le fichier a été modifié.") from None
    inflate = zlib.decompressobj(wbits=-15)  # deflate brut, sans en-tête zlib
    try:
        clair = inflate.decompress(comprime, entete.longueur_claire + 1)
    except zlib.error:
        raise Refus("Contenu compressé illisible.") from None
    if len(clair) != entete.longueur_claire or not inflate.eof or inflate.unused_data or inflate.unconsumed_tail:
        raise Refus("Longueur après décompression incohérente.")
    return entete, clair


def contenu(entete, clair):
    """Contenu d'un lot authentifié : schéma connu, même source que l'en-tête, au moins un enregistrement."""
    try:
        objet = json.loads(clair.decode("utf-8"))
    except ValueError:
        raise Refus("Contenu du lot illisible.") from None
    schema = objet.get("schema") if isinstance(objet, dict) else None
    if type(schema) is not int or schema != 1:
        raise Refus(f"Schéma de contenu inconnu ({schema}).")
    enregistrements = objet.get("events")
    if objet.get("source") != entete.source or not isinstance(enregistrements, list) or not enregistrements:
        raise Refus("Contenu incohérent avec l'en-tête.")
    return objet


def lire_fichier(chemin):
    try:
        etat = os.stat(chemin)
        if getattr(etat, "st_flags", 0) & A_LA_DEMANDE:
            raise Refus("Fichier « à la demande », absent du disque : ce n'est pas une copie.")
        if etat.st_size > MAXIMUM + 65536 + 1024:
            raise Refus("Fichier trop grand pour un lot.")
        with open(chemin, "rb") as fichier:
            return fichier.read()
    except OSError:
        raise Refus("Fichier illisible.") from None


def lire_manifeste(chemin):
    """Lignes d'un etat.json (file d'attente de l'iPhone) ou d'un recus-mac.json (reçus de l'outil du Mac)."""
    try:
        objet = json.loads(lire_fichier(chemin).decode("utf-8"))
        lignes = objet["lots"] if "lots" in objet else objet["receipts"]
        return {ligne["sequence"]: (ligne["sha256"], ligne["size"], ligne["batchID"]) for ligne in lignes}
    except (ValueError, KeyError, TypeError):
        raise Refus("Manifeste illisible : un fichier etat.json ou recus-mac.json est attendu.") from None


def controler(dossier, cles=None, manifeste=None):
    """Contrôle d'un dossier de lots : intégrité de chaque lot, ordre, absence de trou.

    Sans clé : en-têtes, rangs de 1 à N sans trou ni doublon, empreinte du lot précédent, manifeste s'il est donné.
    Avec `cles` : chaque lot dont la clé est connue est en plus déchiffré et authentifié.
    La disparition des DERNIERS lots ne se voit que contre un manifeste.
    Rend (rapport, contenus) : `contenus` est la liste (en-tête, objet, clair) des lots authentifiés, dans l'ordre.
    """
    try:
        noms = sorted(nom for nom in os.listdir(dossier) if nom.startswith("gp-") and nom.endswith(".gpar"))
    except OSError:
        raise Refus("Dossier de lots illisible.") from None
    problemes, entrees = [], []
    for nom in noms:
        try:
            lot = lire_fichier(os.path.join(dossier, nom))
            entrees.append((lire_entete(lot), nom, lot, hashlib.sha256(lot).digest()))
        except Refus as refus:
            problemes.append(f"{nom} : {refus}")
    entrees.sort(key=lambda entree: (entree[0].rang, entree[1]))

    rapport = {"lots": len(entrees), "authentifies": 0, "sans_cle": 0, "enregistrements": 0, "intact_jusqu_a": 0,
               "problemes": problemes}
    contenus = []
    suivant, precedent, casse, position = 1, ZERO, False, 0
    while position < len(entrees):
        entete, _, lot, empreinte = entrees[position]
        rang = entete.rang
        jumeaux = 1
        while position + jumeaux < len(entrees) and entrees[position + jumeaux][0].rang == rang:
            jumeaux += 1
        position += jumeaux
        sain = True
        if jumeaux > 1:
            problemes.append(f"Le rang {rang} est porté par {jumeaux} fichiers : un lot a été copié ou ajouté.")
            sain = False
        if rang != suivant:
            problemes.append(f"Le lot de rang {suivant} manque." if rang == suivant + 1
                             else f"Les lots de rang {suivant} à {rang - 1} manquent.")
            sain = False
        elif entete.precedent != precedent:
            problemes.append(f"Le lot de rang {rang} ne suit pas le lot de rang {rang - 1} présent : "
                             "l'un des deux a été remplacé ou modifié.")
            sain = False
        if manifeste is not None and jumeaux == 1:
            if rang not in manifeste:
                problemes.append(f"Le lot de rang {rang} n'est pas dans le manifeste.")
                sain = False
            elif manifeste[rang] != (empreinte.hex(), len(lot), entete.lot.hex()):
                problemes.append(f"Le lot de rang {rang} diffère du manifeste (taille, empreinte ou identifiant).")
                sain = False
        if cles is not None and jumeaux == 1:
            try:
                _, clair = ouvrir(lot, cles)
                objet = contenu(entete, clair)
                rapport["authentifies"] += 1
                rapport["enregistrements"] += len(objet["events"])
                contenus.append((entete, objet, clair))
            except CleAbsente:
                rapport["sans_cle"] += 1
            except Refus as refus:
                problemes.append(f"Lot de rang {rang} : {refus}")
                sain = False
        if not sain:
            casse = True
        if not casse:
            rapport["intact_jusqu_a"] = rang
        suivant = rang + 1
        precedent = empreinte if jumeaux == 1 else b""
    if manifeste is not None:
        presents = {entree[0].rang for entree in entrees}
        manquants = sorted(rang for rang in manifeste if isinstance(rang, int) and rang not in presents and rang >= suivant)
        if manquants:
            problemes.append(f"Le lot de rang {manquants[0]}, inscrit au manifeste, manque." if len(manquants) == 1
                             else f"Les lots de rang {manquants[0]} à {manquants[-1]}, inscrits au manifeste, manquent.")
    return rapport, contenus


def demander_cles():
    """Codes de récupération, sans affichage. Rend le dictionnaire identifiant de clé vers clé."""
    codes = []
    if sys.stdin.isatty():
        with warnings.catch_warnings():
            # Si la saisie ne peut pas être masquée, on refuse plutôt que d'afficher le code.
            warnings.simplefilter("error", getpass.GetPassWarning)
            try:
                while True:
                    saisie = getpass.getpass("Code de récupération (ligne vide pour terminer) : ")
                    if not saisie.strip():
                        break
                    codes.append(saisie)
            except getpass.GetPassWarning:
                raise Refus("La saisie ne peut pas être masquée dans ce terminal : le code n'est pas demandé.") from None
    else:
        codes = [ligne for ligne in sys.stdin.read().splitlines() if ligne.strip()]
    if not codes:
        raise Refus("Aucun code de récupération fourni.")
    cles = {}
    for code in codes:
        cle = cle_du_code(code)
        cles[identifiant_de_cle(cle)] = cle
    return cles


def sortie_libre(chemin):
    if os.path.lexists(chemin):
        raise Refus("Le fichier de sortie existe déjà : il n'est jamais remplacé.")


def ecrire_sortie(chemin, octets):
    """Crée le fichier (jamais de remplacement), lisible par son seul propriétaire."""
    try:
        descripteur = os.open(chemin, os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0), 0o600)
    except FileExistsError:
        raise Refus("Le fichier de sortie existe déjà : il n'est jamais remplacé.") from None
    except OSError:
        raise Refus("Impossible de créer le fichier de sortie.") from None
    try:
        with os.fdopen(descripteur, "wb") as fichier:
            fichier.write(octets)
            fichier.flush()
            os.fsync(fichier.fileno())
    except OSError:
        try:
            os.unlink(chemin)  # seulement le fichier que cette commande vient de créer
        except OSError:
            pass
        raise Refus("Écriture du fichier de sortie impossible : aucun fichier clair partiel n'est laissé.") from None


def analyser(arguments):
    """Analyse sans jamais répéter un argument : un code tapé par erreur n'est pas renvoyé à l'écran."""
    permises = {"entete": (), "verifier": ("--manifeste",), "lire": ("--sortie",), "restaurer": ("--sortie", "--manifeste")}
    if not arguments or arguments[0] not in permises:
        raise Usage()
    commande, reste = arguments[0], list(arguments[1:])
    options, cibles = {}, []
    while reste:
        mot = reste.pop(0)
        if mot in permises[commande] and mot not in options and reste:
            options[mot] = reste.pop(0)
        elif mot.startswith("-"):
            raise Usage()
        else:
            cibles.append(mot)
    if len(cibles) != 1 or (commande in ("lire", "restaurer") and "--sortie" not in options):
        raise Usage()
    return commande, cibles[0], options


def afficher_controle(rapport, avec_cles):
    print(f"Lots lus : {rapport['lots']}")
    print(f"Suite intacte jusqu'au rang : {rapport['intact_jusqu_a']}")
    if avec_cles:
        print(f"Lots authentifiés : {rapport['authentifies']}")
    for probleme in rapport["problemes"]:
        print(f"Refus : {probleme}")


def executer(commande, cible, options):
    if commande == "entete":
        lot = lire_fichier(cible)
        entete = lire_entete(lot)
        creation = datetime.datetime.fromtimestamp(entete.creation_ms / 1000, datetime.timezone.utc)
        print("Version du format : 1")
        print(f"Source : {entete.source}")
        print(f"Rang dans l'archive : {entete.rang}")
        print(f"Identifiant du lot : {entete.lot.hex()}")
        print(f"Identifiant de la clé : {entete.cle.hex()}")
        print(f"Empreinte du lot précédent : {entete.precedent.hex()}")
        print(f"Date de création : {creation.isoformat(timespec='milliseconds')}")
        print(f"Longueur du contenu : {entete.longueur_claire} octets")
        print(f"Taille du fichier : {len(lot)} octets")
        print(f"Empreinte SHA-256 du fichier : {hashlib.sha256(lot).hexdigest()}")
        print("En-tête lu sans clé : il n'est prouvé authentique qu'au déchiffrement.")
        return 0

    manifeste = lire_manifeste(options["--manifeste"]) if "--manifeste" in options else None

    if commande == "verifier":
        rapport, _ = controler(cible, manifeste=manifeste)
        afficher_controle(rapport, avec_cles=False)
        if rapport["lots"] == 0:
            print("Refus : aucun lot dans ce dossier.")
        if rapport["problemes"] or rapport["lots"] == 0:
            return 1
        if manifeste is None:
            # Chaque lot porte l'empreinte du précédent : rien, dans les fichiers, ne tient le dernier.
            print(f"Le dernier lot (rang {rapport['intact_jusqu_a']}) n'est couvert par aucune empreinte. Seuls un manifeste"
                  " (--manifeste) ou le code de récupération prouvent qu'il n'a pas changé et qu'aucun lot ne manque après lui.")
        print("Contrôle sans clé réussi : ordre, absence de trou et empreintes. L'authenticité de chaque lot se prouve"
              " avec « restaurer » et le code de récupération.")
        return 0

    sortie = options["--sortie"]
    sortie_libre(sortie)

    if commande == "lire":
        lot = lire_fichier(cible)
        lire_entete(lot)  # refus avant de demander le code si le fichier n'est pas un lot
        entete, clair = ouvrir(lot, demander_cles())
        objet = contenu(entete, clair)
        ecrire_sortie(sortie, clair)
        print(f"Lot authentifié : rang {entete.rang}, source {entete.source}, {len(objet['events'])} enregistrements.")
        print(f"Contenu écrit dans : {sortie}")
        return 0

    rapport, contenus = controler(cible, cles=demander_cles(), manifeste=manifeste)
    afficher_controle(rapport, avec_cles=True)
    if rapport["lots"] == 0:
        raise Refus("Aucun lot dans ce dossier.")
    if rapport["problemes"]:
        raise Refus("L'archive n'est pas intègre : rien n'est écrit.")
    if rapport["sans_cle"] or len(contenus) != rapport["lots"]:
        raise Refus(f"La clé de {rapport['sans_cle']} lot(s) manque : fournis tous les codes de récupération, un par ligne."
                    " Rien n'est écrit.")
    resultat = {"format": "gluciprote-archive-restauree", "version": 1, "lots": [
        {"rang": entete.rang, "source": entete.source, "identifiant": entete.lot.hex(), "creation_ms": entete.creation_ms,
         "contenu": objet} for entete, objet, _ in contenus]}
    ecrire_sortie(sortie, json.dumps(resultat, ensure_ascii=False, sort_keys=True, indent=1).encode("utf-8"))
    print(f"Archive restaurée : {rapport['lots']} lots, {rapport['enregistrements']} enregistrements, dans l'ordre.")
    print(f"Contenu écrit dans : {sortie}")
    return 0


def main(arguments):
    try:
        return executer(*analyser(arguments))
    except Usage:
        sys.stderr.write("Usage :\n" + USAGE)
        return 2
    except Refus as refus:
        sys.stderr.write(f"Refus : {refus}\n")
        return 1
    except KeyboardInterrupt:
        sys.stderr.write("\nInterrompu.\n")
        return 130
    except Exception as erreur:  # aucune trace d'exécution : rien de sensible ne peut s'afficher
        sys.stderr.write(f"Erreur inattendue ({type(erreur).__name__}).\n")
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
