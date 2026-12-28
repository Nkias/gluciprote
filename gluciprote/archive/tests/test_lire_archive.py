"""Essais du lecteur indépendant. Données, clés et codes fictifs uniquement.

    python -I -B -m unittest discover -s gluciprote/archive/tests -v      (Python avec la bibliothèque « cryptography »)
"""
import hashlib
import importlib.util
import json
import os
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

ICI = os.path.dirname(os.path.abspath(__file__))
LECTEUR = os.path.join(os.path.dirname(ICI), "lire-archive.py")


def charger(nom, chemin):
    spec = importlib.util.spec_from_file_location(nom, chemin)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


lecteur = charger("lire_archive", LECTEUR)
fabrique = charger("fabriquer_lot_fictif", os.path.join(ICI, "fabriquer_lot_fictif.py"))

CODE = fabrique.code_de_recuperation()
AUTRE_CODE = fabrique.code_de_recuperation(fabrique.AUTRE_CLE)
CLES = {fabrique.identifiant_de_cle(): fabrique.CLE}


class FormatTests(unittest.TestCase):
    def setUp(self):
        self.clair = fabrique.contenu(1)
        self.lot = fabrique.sceller(self.clair)

    def test_vecteur_public_de_la_specification_gcm(self):
        """Vecteur n° 16 de la spécification GCM (McGrew et Viega) : le même que dans les essais Swift."""
        cle = bytes.fromhex("feffe9928665731c6d6a8f9467308308feffe9928665731c6d6a8f9467308308")
        nonce = bytes.fromhex("cafebabefacedbaddecaf888")
        clair = bytes.fromhex("d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a72"
                              "1c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39")
        associees = bytes.fromhex("feedfacedeadbeeffeedfacedeadbeefabaddad2")
        attendu = bytes.fromhex("522dc1f099567d07f47f37a32a84427d643a8cdcbfe5c0c97598a2bd2555d1aa"
                                "8cb08e48590dbb3da7b08b1056828838c5f61e6393ba7a0abcc9f662"
                                "76fc6ece0f4e1768cddf8853bb2d551b")
        self.assertEqual(AESGCM(cle).encrypt(nonce, clair, associees), attendu)

    def test_code_de_recuperation(self):
        # Même valeur que dans les essais Swift (FormatTests.testRecoveryCode).
        self.assertEqual(CODE, "GPK1 BPIU 5SAA AEBA GBAF AYDQ QCIK BMGA 2DQP CAIR EEYU CULB OGAZ DINR YHI6 D4KN JF5T")
        self.assertEqual(lecteur.cle_du_code(CODE), fabrique.CLE)
        self.assertEqual(lecteur.cle_du_code("  " + CODE.lower().replace(" ", "\n")), fabrique.CLE)
        self.assertEqual(lecteur.cle_du_code(AUTRE_CODE), fabrique.AUTRE_CLE)
        self.assertEqual(lecteur.identifiant_de_cle(fabrique.CLE).hex(), "0bd14ec8a4fe19d5c474f430360f4cb6")
        for position, caractere in enumerate(CODE):
            if caractere == " ":
                continue
            faute = CODE[:position] + ("B" if caractere == "A" else "A") + CODE[position + 1:]
            with self.assertRaises(lecteur.Refus, msg=f"caractère {position}"):
                lecteur.cle_du_code(faute)
        for mauvais in ["", "GPK1 ABCD", CODE.replace("GPK1", "GPK2"), CODE + " AAAA", CODE.replace("B", "1")]:
            with self.assertRaises(lecteur.Refus):
                lecteur.cle_du_code(mauvais)

    def test_aller_retour_et_en_tete(self):
        entete, clair = lecteur.ouvrir(self.lot, CLES)
        self.assertEqual(clair, self.clair)
        self.assertEqual((entete.rang, entete.source, entete.precedent), (1, "essai", bytes(32)))
        self.assertEqual(entete.cle, fabrique.identifiant_de_cle())
        self.assertEqual(entete.creation_ms, fabrique.T0)
        self.assertEqual(lecteur.contenu(entete, clair)["events"][0]["id"], "fictif-python-1-0")
        self.assertNotIn(b"fictif", self.lot, "aucun texte clair dans le lot")

    def test_chaque_octet_modifie_est_refuse(self):
        for position in range(len(self.lot)):
            modifie = bytearray(self.lot)
            modifie[position] ^= 1
            with self.assertRaises(lecteur.Refus, msg=f"octet {position}"):
                lecteur.ouvrir(bytes(modifie), CLES)

    def test_chaque_troncature_et_toute_rallonge_sont_refusees(self):
        for longueur in range(len(self.lot)):
            with self.assertRaises(lecteur.Refus, msg=f"longueur {longueur}"):
                lecteur.ouvrir(self.lot[:longueur], CLES)
            with self.assertRaises(lecteur.Refus, msg=f"longueur {longueur}"):
                lecteur.lire_entete(self.lot[:longueur])
        with self.assertRaises(lecteur.Refus):
            lecteur.ouvrir(self.lot + b"\0", CLES)

    def test_version_inconnue_nommee(self):
        for lot in [fabrique.sceller(self.clair, version=2), b"GPAR" + bytes([2, 0, 0])]:
            with self.assertRaises(lecteur.Refus) as refus:
                lecteur.lire_entete(lot)
            self.assertIn("Version de format inconnue (2)", str(refus.exception))
        with self.assertRaises(lecteur.Refus) as refus:
            lecteur.lire_entete(b"ZZZZ" + bytes(200))
        self.assertIn("pas un lot Gluciprote", str(refus.exception))

    def test_mauvaise_cle(self):
        autres = {fabrique.identifiant_de_cle(fabrique.AUTRE_CLE): fabrique.AUTRE_CLE}
        with self.assertRaises(lecteur.CleAbsente):
            lecteur.ouvrir(self.lot, autres)
        # Identifiant de clé maquillé : la mauvaise clé échoue alors au contrôle d'authenticité.
        maquille = self.lot[:8] + fabrique.identifiant_de_cle(fabrique.AUTRE_CLE) + self.lot[24:]
        with self.assertRaises(lecteur.Refus) as refus:
            lecteur.ouvrir(maquille, autres)
        self.assertIn("authenticité", str(refus.exception))

    def test_decompression_bornee_a_la_longueur_annoncee(self):
        gros = bytes(1_000_000)
        with self.assertRaises(lecteur.Refus) as refus:
            lecteur.ouvrir(fabrique.sceller(gros, longueur_annoncee=10), CLES)
        self.assertIn("décompression", str(refus.exception))
        with self.assertRaises(lecteur.Refus):
            lecteur.ouvrir(fabrique.sceller(self.clair, longueur_annoncee=len(self.clair) + 1), CLES)
        self.assertEqual(lecteur.ouvrir(fabrique.sceller(gros), CLES)[1], gros)

    def test_rang_et_empreinte_du_precedent_coherents(self):
        empreinte = hashlib.sha256(b"x").digest()
        for rang, precedent in [(0, bytes(32)), (1, empreinte), (3, bytes(32)), (2 ** 64 - 1, empreinte)]:
            with self.assertRaises(lecteur.Refus, msg=f"rang {rang}"):
                lecteur.lire_entete(fabrique.sceller(self.clair, rang=rang, precedent=precedent))
        self.assertEqual(lecteur.lire_entete(fabrique.sceller(self.clair, rang=2, precedent=empreinte)).rang, 2)

    def test_nom_de_source_et_contenu_refuses(self):
        for source in ["A/..", "a b", "É", ""]:
            with self.assertRaises(lecteur.Refus, msg=source):
                lecteur.lire_entete(fabrique.sceller(self.clair, source=source))
        # Contenu d'un schéma inconnu, ou d'une autre source que celle de l'en-tête.
        for clair in [self.clair.replace(b'"schema":1', b'"schema":2'), self.clair.replace(b'"schema":1', b'"schema":true'),
                      fabrique.contenu(1, source="autre"), b"pas du JSON"]:
            entete, relu = lecteur.ouvrir(fabrique.sceller(clair), CLES)
            with self.assertRaises(lecteur.Refus):
                lecteur.contenu(entete, relu)


class CommandeTests(unittest.TestCase):
    """La commande elle-même, lancée comme le fera son utilisateur."""

    def setUp(self):
        self.racine = tempfile.mkdtemp(prefix="gpar-python-")
        self.dossier = os.path.join(self.racine, "lots")
        self.chemins, self.derniere = fabrique.ecrire_suite(self.dossier, 4)
        self.sortie = os.path.join(self.racine, "clair.json")

    def tearDown(self):
        shutil.rmtree(self.racine)

    def lancer(self, *arguments, entree=CODE + "\n"):
        resultat = subprocess.run([sys.executable, "-I", "-B", LECTEUR, *arguments], input=entree, capture_output=True, text=True)
        # Ni le code ni la clé n'apparaissent jamais dans ce que la commande affiche.
        for texte in (resultat.stdout, resultat.stderr):
            for secret in (CODE, CODE.replace(" ", ""), AUTRE_CODE, fabrique.CLE.hex(), fabrique.AUTRE_CLE.hex()):
                self.assertNotIn(secret, texte)
        return resultat

    def refuse(self, attendu, *arguments, entree=CODE + "\n"):
        resultat = self.lancer(*arguments, entree=entree)
        self.assertEqual(resultat.returncode, 1, resultat.stdout + resultat.stderr)
        self.assertIn(attendu, resultat.stdout + resultat.stderr)
        self.assertFalse(os.path.lexists(self.sortie), "aucun fichier clair n'est créé après un refus")
        self.assertEqual(os.listdir(self.racine), ["lots"])
        return resultat

    def manifeste(self):
        lignes = []
        for rang, chemin in enumerate(self.chemins, start=1):
            with open(chemin, "rb") as fichier:
                lot = fichier.read()
            lignes.append({"sequence": rang, "sha256": hashlib.sha256(lot).hexdigest(), "size": len(lot),
                           "batchID": (bytes([rang]) * 16).hex()})
        chemin = os.path.join(self.racine, "etat.json")
        with open(chemin, "w", encoding="utf-8") as fichier:
            json.dump({"version": 1, "lots": lignes}, fichier)
        return chemin

    def test_restaurer_rend_tout_dans_l_ordre(self):
        resultat = self.lancer("restaurer", self.dossier, "--sortie", self.sortie)
        self.assertEqual(resultat.returncode, 0, resultat.stderr)
        self.assertIn("4 lots, 203 enregistrements", resultat.stdout)
        with open(self.sortie, encoding="utf-8") as fichier:
            relu = json.load(fichier)
        self.assertEqual([lot["rang"] for lot in relu["lots"]], [1, 2, 3, 4])
        for lot in relu["lots"]:
            with open(os.path.join(self.dossier, f"attendu-{lot['rang']}.json"), encoding="utf-8") as fichier:
                self.assertEqual(lot["contenu"], json.load(fichier))
        self.assertEqual(stat.S_IMODE(os.stat(self.sortie).st_mode), 0o600, "lisible par son seul propriétaire")

    def test_lire_un_lot_rend_le_clair_exact(self):
        resultat = self.lancer("lire", self.chemins[1], "--sortie", self.sortie)
        self.assertEqual(resultat.returncode, 0, resultat.stderr)
        self.assertIn("rang 2, source essai, 200 enregistrements", resultat.stdout)
        with open(self.sortie, "rb") as fichier, open(os.path.join(self.dossier, "attendu-2.json"), "rb") as attendu:
            self.assertEqual(fichier.read(), attendu.read())

    def test_mauvais_code_refuse(self):
        self.refuse("Aucun des codes fournis", "lire", self.chemins[0], "--sortie", self.sortie, entree=AUTRE_CODE + "\n")
        self.refuse("Code de récupération incorrect", "lire", self.chemins[0], "--sortie", self.sortie, entree="GPK1 ABCD\n")
        self.refuse("Aucun code de récupération", "lire", self.chemins[0], "--sortie", self.sortie, entree="")
        self.refuse("fournis tous les codes", "restaurer", self.dossier, "--sortie", self.sortie, entree=AUTRE_CODE + "\n")

    def test_lot_modifie_refuse(self):
        with open(self.chemins[2], "r+b") as fichier:
            fichier.seek(-20, os.SEEK_END)
            octet = fichier.read(1)
            fichier.seek(-20, os.SEEK_END)
            fichier.write(bytes([octet[0] ^ 1]))
        self.refuse("authenticité", "lire", self.chemins[2], "--sortie", self.sortie)
        resultat = self.refuse("n'est pas intègre", "restaurer", self.dossier, "--sortie", self.sortie)
        self.assertIn("Lot de rang 3", resultat.stdout)
        # Sans clé, le lot abîmé se voit au lot suivant, qui ne reconnaît plus son empreinte.
        resultat = self.lancer("verifier", self.dossier)
        self.assertEqual(resultat.returncode, 1)
        self.assertIn("rang 4 ne suit pas le lot de rang 3", resultat.stdout)
        self.assertIn("Suite intacte jusqu'au rang : 3", resultat.stdout)

    def test_lot_tronque_refuse(self):
        with open(self.chemins[1], "r+b") as fichier:
            fichier.truncate(os.path.getsize(self.chemins[1]) - 7)
        self.refuse("tronqué", "lire", self.chemins[1], "--sortie", self.sortie)
        resultat = self.refuse("n'est pas intègre", "restaurer", self.dossier, "--sortie", self.sortie)
        self.assertIn("Le lot de rang 2 manque.", resultat.stdout)
        self.assertIn("Suite intacte jusqu'au rang : 1", resultat.stdout)

    def test_version_inconnue_refusee(self):
        with open(self.chemins[0], "r+b") as fichier:
            fichier.seek(4)
            fichier.write(bytes([2]))
        self.refuse("Version de format inconnue (2)", "lire", self.chemins[0], "--sortie", self.sortie)
        self.refuse("n'est pas intègre", "restaurer", self.dossier, "--sortie", self.sortie)

    def test_trou_doublon_et_lot_etranger_refuses(self):
        # Lot étranger : authentique, de même rang, mais d'une autre archive.
        etranger = fabrique.sceller(fabrique.contenu(3), rang=3, precedent=hashlib.sha256(b"autre archive").digest())
        with open(self.chemins[2], "wb") as fichier:
            fichier.write(etranger)
        resultat = self.refuse("n'est pas intègre", "restaurer", self.dossier, "--sortie", self.sortie)
        self.assertIn("rang 3 ne suit pas le lot de rang 2", resultat.stdout)
        # Doublon : le même rang porté par deux fichiers.
        shutil.copy(self.chemins[1], os.path.join(self.dossier, "gp-copie-du-lot-2.gpar"))
        resultat = self.refuse("n'est pas intègre", "restaurer", self.dossier, "--sortie", self.sortie)
        self.assertIn("Le rang 2 est porté par 2 fichiers", resultat.stdout)
        # Trou : un lot retiré au milieu.
        os.rename(self.chemins[1], os.path.join(self.dossier, "retire.autre"))
        os.rename(os.path.join(self.dossier, "gp-copie-du-lot-2.gpar"), os.path.join(self.dossier, "retire.encore"))
        resultat = self.refuse("n'est pas intègre", "restaurer", self.dossier, "--sortie", self.sortie)
        self.assertIn("Le lot de rang 2 manque.", resultat.stdout)

    def test_fin_perdue_vue_contre_le_manifeste(self):
        manifeste = self.manifeste()
        resultat = self.lancer("verifier", self.dossier, "--manifeste", manifeste)
        self.assertEqual(resultat.returncode, 0, resultat.stdout)
        os.rename(self.chemins[3], os.path.join(self.dossier, "retire.autre"))
        os.rename(self.chemins[2], os.path.join(self.dossier, "retire.encore"))
        resultat = self.lancer("verifier", self.dossier)
        self.assertEqual(resultat.returncode, 0, "sans manifeste, la fin perdue ne se voit pas")
        resultat = self.lancer("verifier", self.dossier, "--manifeste", manifeste)
        self.assertEqual(resultat.returncode, 1)
        self.assertIn("rang 3 à 4, inscrits au manifeste, manquent", resultat.stdout)
        resultat = self.lancer("restaurer", self.dossier, "--sortie", self.sortie, "--manifeste", manifeste)
        self.assertEqual(resultat.returncode, 1)
        self.assertFalse(os.path.lexists(self.sortie))

    def test_dernier_lot_modifie_vu_contre_le_manifeste_ou_avec_le_code(self):
        """Sans clé ni manifeste, aucune empreinte ne couvre le dernier lot : la commande le dit."""
        manifeste = self.manifeste()
        resultat = self.lancer("verifier", self.dossier, "--manifeste", manifeste, entree="")
        self.assertEqual(resultat.returncode, 0, resultat.stdout)
        self.assertNotIn("couvert par aucune empreinte", resultat.stdout)
        with open(self.chemins[3], "r+b") as fichier:
            fichier.seek(-20, os.SEEK_END)
            octet = fichier.read(1)
            fichier.seek(-20, os.SEEK_END)
            fichier.write(bytes([octet[0] ^ 1]))
        resultat = self.lancer("verifier", self.dossier, entree="")
        self.assertEqual(resultat.returncode, 0, "limite connue du contrôle sans clé ni manifeste")
        self.assertIn("Le dernier lot (rang 4) n'est couvert par aucune empreinte", resultat.stdout)
        resultat = self.lancer("verifier", self.dossier, "--manifeste", manifeste, entree="")
        self.assertEqual(resultat.returncode, 1)
        self.assertIn("Le lot de rang 4 diffère du manifeste", resultat.stdout)
        # Avec le code, sans manifeste : l'étiquette du lot modifié ne passe plus, rien n'est écrit.
        resultat = self.lancer("restaurer", self.dossier, "--sortie", self.sortie)
        self.assertEqual(resultat.returncode, 1)
        self.assertIn("Lot de rang 4 : Le lot ne passe pas le contrôle d'authenticité", resultat.stdout)
        self.assertIn("n'est pas intègre", resultat.stderr)
        self.assertFalse(os.path.lexists(self.sortie))

    def test_rotation_demande_tous_les_codes(self):
        fabrique.ecrire_suite(self.dossier, 2, cle=fabrique.AUTRE_CLE, depuis=5, precedent=self.derniere)
        self.refuse("La clé de 2 lot(s) manque", "restaurer", self.dossier, "--sortie", self.sortie)
        resultat = self.lancer("restaurer", self.dossier, "--sortie", self.sortie, entree=f"{AUTRE_CODE}\n\n{CODE}\n")
        self.assertEqual(resultat.returncode, 0, resultat.stderr)
        with open(self.sortie, encoding="utf-8") as fichier:
            self.assertEqual([lot["rang"] for lot in json.load(fichier)["lots"]], [1, 2, 3, 4, 5, 6])

    def test_sortie_existante_jamais_remplacee(self):
        with open(self.sortie, "w", encoding="utf-8") as fichier:
            fichier.write("fichier fictif déjà présent")
        for commande, cible in (("lire", self.chemins[0]), ("restaurer", self.dossier)):
            resultat = self.lancer(commande, cible, "--sortie", self.sortie)
            self.assertEqual(resultat.returncode, 1)
            self.assertIn("jamais remplacé", resultat.stderr)
        with open(self.sortie, encoding="utf-8") as fichier:
            self.assertEqual(fichier.read(), "fichier fictif déjà présent")
        os.remove(self.sortie)
        os.symlink(os.path.join(self.racine, "ailleurs.json"), self.sortie)
        resultat = self.lancer("lire", self.chemins[0], "--sortie", self.sortie)
        self.assertEqual(resultat.returncode, 1)
        self.assertFalse(os.path.exists(os.path.join(self.racine, "ailleurs.json")), "un lien n'est jamais suivi")

    def test_code_en_argument_refuse_sans_echo(self):
        for arguments in (["lire", self.chemins[0], "--sortie", self.sortie, *CODE.split()],
                          ["lire", self.chemins[0], "--sortie", self.sortie, "--code", CODE],
                          ["restaurer", self.dossier, CODE, "--sortie", self.sortie]):
            resultat = self.lancer(*arguments, entree="")
            self.assertEqual(resultat.returncode, 2)
            self.assertIn("jamais accepté en argument", resultat.stderr)
            self.assertFalse(os.path.lexists(self.sortie))

    def test_verifier_et_entete_sans_cle(self):
        resultat = self.lancer("verifier", self.dossier, entree="")
        self.assertEqual(resultat.returncode, 0, resultat.stdout)
        self.assertIn("Lots lus : 4", resultat.stdout)
        self.assertIn("Suite intacte jusqu'au rang : 4", resultat.stdout)
        resultat = self.lancer("entete", self.chemins[1], entree="")
        self.assertEqual(resultat.returncode, 0, resultat.stderr)
        self.assertIn("Rang dans l'archive : 2", resultat.stdout)
        self.assertIn("Source : essai", resultat.stdout)
        self.assertNotIn("fictif", resultat.stdout)
        vide = os.path.join(self.racine, "vide")
        os.mkdir(vide)
        resultat = self.lancer("verifier", vide, entree="")
        self.assertEqual(resultat.returncode, 1)
        self.assertIn("aucun lot", resultat.stdout)


if __name__ == "__main__":
    unittest.main()
