"""Écrit des lots au format GPAR sans passer par Swift, avec une clé FICTIVE : sert aux essais seulement.

    fabriquer_lot_fictif.py <dossier> [nombre de lots]
        écrit une suite de lots chaînés (gp-….gpar) et, pour chacun, son contenu attendu (attendu-<rang>.json)

Ce fichier est la seconde écriture du format : il ne partage aucun code avec le lecteur ni avec Swift.
"""
import base64
import hashlib
import json
import os
import struct
import sys
import zlib

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

CLE = bytes(range(32))  # clé fictive des essais, jamais utilisée par l'application
AUTRE_CLE = bytes(range(100, 132))  # seconde clé fictive
ZERO = bytes(32)
T0 = 1_800_000_000_000  # date fictive, en millisecondes


def identifiant_de_cle(cle=CLE):
    return hashlib.sha256(b"GPAR key id" + cle).digest()[:16]


def code_de_recuperation(cle=CLE):
    charge = identifiant_de_cle(cle)[:4] + cle
    charge += hashlib.sha256(charge).digest()[:4]
    texte = base64.b32encode(charge).decode()
    return " ".join(["GPK1"] + [texte[i:i + 4] for i in range(0, len(texte), 4)])


def contenu(rang, source="essai", nombre=1):
    """Contenu fictif d'un lot : aucun relevé, aucune donnée réelle."""
    enregistrements = [
        {"id": f"fictif-python-{rang}-{n}", "date": T0 + (rang * 1000 + n) * 60_000, "kind": "message",
         "fields": {"titre": f"Essai fictif {rang} écrit par Python", "texte": "Aucune donnée réelle, accents : é è à ç."}}
        for n in range(nombre)]
    return json.dumps({"schema": 1, "source": source, "cursor": f"curseur-{rang}", "events": enregistrements},
                      ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()


def sceller(clair, cle=CLE, rang=1, precedent=ZERO, source="essai", identifiant=None, creation=T0, nonce=None,
            version=1, longueur_annoncee=None):
    deflate = zlib.compressobj(wbits=-15)  # deflate brut, sans en-tête zlib
    comprime = deflate.compress(clair) + deflate.flush()
    nonce = nonce or os.urandom(12)
    identifiant = identifiant or bytes([rang % 256]) * 16
    nom = source.encode()
    entete = (b"GPAR" + bytes([version, 1, 0, 0]) + identifiant_de_cle(cle) + identifiant
              + struct.pack(">Q", rang) + precedent
              + struct.pack(">QQQB", creation, longueur_annoncee or len(clair), len(comprime), len(nom)) + nom + nonce)
    return entete + AESGCM(cle).encrypt(nonce, comprime, entete)


def nom_de_fichier(rang, source="essai", identifiant=None):
    identifiant = identifiant or bytes([rang % 256]) * 16
    return f"gp-{rang:08d}-{source}-{identifiant.hex()}.gpar"


def ecrire_suite(dossier, nombre, cle=CLE, depuis=1, precedent=ZERO, source="essai"):
    """Écrit `nombre` lots chaînés et rend (chemins, empreinte du dernier lot)."""
    os.makedirs(dossier, exist_ok=True)
    chemins = []
    for rang in range(depuis, depuis + nombre):
        clair = contenu(rang, source, nombre=200 if rang % 3 == 2 else 1)
        lot = sceller(clair, cle=cle, rang=rang, precedent=precedent, source=source, creation=T0 + rang * 1000)
        chemin = os.path.join(dossier, nom_de_fichier(rang, source))
        with open(chemin, "wb") as f:
            f.write(lot)
        with open(os.path.join(dossier, f"attendu-{rang}.json"), "wb") as f:
            f.write(clair)
        precedent = hashlib.sha256(lot).digest()
        chemins.append(chemin)
    return chemins, precedent


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    ecrits, _ = ecrire_suite(sys.argv[1], int(sys.argv[2]) if len(sys.argv) == 3 else 4)
    print(f"{len(ecrits)} lots fictifs écrits par Python dans {sys.argv[1]}")
