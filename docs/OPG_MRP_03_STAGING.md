# OPG-MRP-03 — Staging

Ontwikkelvalidatie afgerond. Productieacceptatie staat open.
Uitgangspunt: feature/mrp-support, HEAD 6a9b0a0c11a8c62164fd3a647a044ffffd0ed41b.
Van de 22 suites zijn er 21 geslaagd. De 65 bootstraptests staan nog open.

## Scope en interfaces

Uitsluitend kandidaatstaging. Geen Oracle-commando's, runtime-inventory,
OPatch-upgrade, database-interactie, approval of operationele MRP-activering.
Patchengine, datapatch, resume, state machine, signer en OEM-wrapper zijn
ongewijzigd. De nieuwe vaste helperacties zijn:

```text
opg_media_stage_root.sh stage-mrp-artifact CYCLE ARTIFACT_SHA256
opg_media_stage_root.sh verify-mrp-stage CYCLE ARTIFACT_SHA256
```

CYCLE voldoet aan `[A-Z][A-Z0-9_-]{2,31}`. ARTIFACT_SHA256 is exact 64 lowercase
hextekens. Beide acties accepteren exact drie argumenten inclusief actienaam;
launcher en Python-dispatcher controleren onafhankelijk dezelfde grens.
Geen CLI-opties voor bronpad, bestemming, key, force, cleanup of commando's.
De sudoers-toelating is uitsluitend voor deze twee acties van de vaste
root-owned launcher. Sudoers-wildcards zijn geen argumentvalidator: de launcher
verwerpt extra argumenten, padtekens en shellfragmenten vóór Python wordt gestart.
Werkelijke visudo- en sudo-autorisatievalidatie blijft een Linux-acceptatiecheck.

Beide acties geven bij succesvolle verificatie:
`MRP_MEDIA_STAGED|<compact JSON stage record>`, exitcode 0, `operational:false`.
Dit is geen legacy READY-record en geen verklaring van uitvoerbaarheid.
Ongeldige inhoud geeft BLOCKED/20, onbetrouwbare I/O UNKNOWN/30; ongeldige
Python-CLI-argumenten 70 en launcherafwijzingen 30, conform de bestaande grenzen.

## Exacte aanlevering en opslag

De root-beheerde hostconfig bepaalt PATCH_ROOT, LOCAL_STAGE_ROOT en de bestaande
APPROVAL_PUBLIC_KEY. Er komt geen nieuwe configuratie- of signing dependency.
Centrale aanlevering door een afzonderlijk bevoegd publicatieproces:

```text
${PATCH_ROOT}/mrp-candidates/<CYCLE>/<ARTIFACT_SHA256>/
    artifact_manifest.json
    artifact_manifest.sig
    <artifacts.mrp.filename>
```

De hash is SHA256 van de originele ondertekende JSON-bytes, niet van opnieuw
geformatteerde JSON. De filename komt uitsluitend uit het gevalideerde manifest.
Bronbestanden zijn reguliere, single-link bestanden; symlinkcomponenten in het
bronpad worden geweigerd. Bronbytes blijven onbetrouwbaar tot signature-,
contract-, size- en hashvalidatie. Dit is geen `opg_cycle.conf`- of active_cycle-route.
Het centrale publicatieproces zelf valt buiten OPG-MRP-03.

Lokale structuur:

```text
${LOCAL_STAGE_ROOT}/
    .locks/media-stage.lock                  bestaande lock, ongewijzigd
    incoming/mrp.<CYCLE>.<SHA256>.<unique>/    tijdelijke kandidaat/evidence
    mrp-staged/<CYCLE>/<ARTIFACT_SHA256>/
        artifact_manifest.json
        artifact_manifest.sig
        stage_manifest.json
        transport/<artifacts.mrp.filename>
        media/<mrp.patch_id>/<subpatch_id>/...
```

Er wordt geen active_stage, active_cycle, runcontext of approval geschreven.
De lokale ZIP blijft bewaard voor onafhankelijke herverificatie. De extra
schijfruimte is een bewuste keuze; een treehash alleen bewijst niet dat de
uitgepakte inhoud overeenkomt met de ondertekende ZIP.

## Bindings en gedeelde ZIP-validatie

`opg_manifest_contracts.validate_mrp_zip` is de ene inhoudelijke MRP-ZIP-validator
voor builder en staging. Zij inspecteert zonder extractie of uitvoering en
retourneert per entry het canonieke pad, type, grootte, SHA256 en execute-bit.

- Alleen de manifestgebonden bundeldirectory is toegestaan als ZIP-root.
- Numerieke directe subdirectories moeten exact de verwachte subpatchset zijn;
  elke subpatch bevat ten minste één regulier payloadbestand.
- Niet-numerieke begeleidende entries binnen de bundel worden behouden en
  gehasht. Zij gelden nooit als beoordeelde metadata of SQL-evidence.
- Geen traversal, lege/dot-padcomponenten, backslashes, dubbele entries,
  drive/colonpaden, control characters, file/directory-conflicten, encryptie,
  links, speciale objecten of inconsistente directorytypes.
- Streaming van elke entry controleert CRC en grootte. De builder blijft
  uitsluitend inspecteren; staging gebruikt de bestaande veilige extractor.

Staging verifieert originele manifestbytes en de verwachte artifacthash. De
publieke sleutel wordt stabiel gelezen; OpenSSL-verificatie en de geregistreerde
sleutelfingerprint gebruiken dezelfde snapshot. Artifact v2, patch_mode MRP,
cycle en beoordeelde metadata worden strikt gevalideerd.

De ZIP wordt éénmaal gekopieerd en gehasht, daarna lokaal opnieuw gehasht.
De kopieerfunctie controleert de grootte van de geopende bron tegen het
ondertekende manifest vóór zij een doelbestand aanmaakt. Tijdens het kopiëren
stopt zij vóór een blok de ondertekende grootte zou overschrijden.
Ruimte wordt gecontroleerd vóór copy en vóór decompressie; inodebehoefte wordt
conservatief uit de ZIP-paden afgeleid. Extractie gebruikt uitsluitend de lokale
kopie. Elk uitgepakt bestand wordt rechtstreeks met de geverifieerde ZIP-entry
vergeleken: volledige bestanden- en directoryset, grootte, hash en execute-bit.
Daarna wordt ook OPG_TREE_HASH_V2 berekend.

`stage_manifest.json` versie 2 bindt mode, operational=false, cycle, identiteit,
artifacthash, sleutelfingerprint, ZIP-hash/grootte, bundel-ID, binary_patch_ids
en treehash. Dit is lokale root-beheerde afgeleide metadata, geen nieuw
ondertekend artifactmanifest. De verifier reconstrueert het record en vereist
de exacte canonieke bytes (UTF-8, sort_keys, LF); booleans en integers zijn
niet uitwisselbaar. Geen wijziging van bestaande JSON-schema's nodig.

Herverificatie leest de signature, contracten en ZIP opnieuw en vergelijkt alle
uitgepakte bytes. Zij vertrouwt niet uitsluitend op lokaal opgeslagen treehashes.
Een gewijzigde trust anchor, extra bestand of extra directory blokkeert.
Bestaande identiteit wordt nooit overschreven of gerepareerd.

## Locking, rechten, installatie en cleanup

Dezelfde `media-stage.lock` als RU/OJVM-staging, apply/resume en cleanup wordt
gebruikt. Publicatie neemt een exclusieve lock; verify een gedeelde lock.
Beide zijn nonblocking: een conflict blokkeert, zonder lockverwijdering.
Publicatie gebeurt via rename binnen dezelfde lokale stagingboom, na volledige
verificatie en het vastzetten van rechten. Een geslaagde rename retourneert
het record dat vóór publicatie is geverifieerd. Een volgende stage-aanroep
voor dezelfde identiteit en de expliciete verify-actie voeren de volledige
verificatie opnieuw uit.

Productierechten:

| Object | Eigenaar:groep | Mode |
|---|---|---|
| mrp-staged en cycle-parents | root:oinstall | 0750 |
| Kandidaatdirectories vóór en na publicatie | root:oinstall | 0750 |
| Niet-executable kandidaatbestanden en metadata | root:oinstall | 0440 |
| Bestanden met ZIP execute-bit | root:oinstall | 0550 |

Alle kandidaatobjecten en specifieke MRP-parentdirectories weigeren extended
access-ACL's en default-ACL's. Onleesbare ACL-metadata geeft UNKNOWN. Geen
stille ACL-reparatie. De bestaande trusted-anchor- en lockchecks blijven gelden.
Alleen de eigenaar root heeft schrijfrecht op kandidaatdirectories. Oracle
heeft via oinstall alleen lees- en doorlooprechten. Linux vereist bij een
rename tussen twee ouders schrijfrecht op de verplaatste directory om de
`..`-verwijzing aan te passen. Daarom gebruikt de niet-root testlauncher
`0750` met de testgebruiker als eigenaar. De bestandsmodi blijven `0440`
en `0550`. De bescherming berust op Unix-rechten en ACL-controles.
Het bestaande Oracle-owned RU/OJVM-uitvoeringsprofiel blijft intact.

Bootstrap installeert aanvullend `opg_manifest_contracts.py` in dezelfde lokale
libexec-directory als de mediahelper, root:root 0755, met dezelfde bronfreeze,
hashcontrole en installatiechecks. Prepare-host controleert ook releasegelijkheid
van deze companion. De MRP-helper laadt alleen naastgelegen gecontroleerde
sourcebytes onder Python -I; CWD/PYTHONPATH en pyc zijn geen fallback.
De privileged loader accepteert in productie alleen root-controlled parents;
root-owned sticky ancestors zijn uitsluitend voor de bestaande expliciete testmodus.
De kleine vertrouwde loader is lokaal in de privileged helper opgenomen: de
helper importeert geen offline builder om de trust boundary te bootstrappen.

Geen automatische MRP-cleanup of generieke purge. De bestaande rungebonden
purge adresseert alleen de legacy ready-boom. Mislukte incoming-data blijft
behouden; ook gedeeltelijk verzegelde kandidaten worden niet hersteld of gewist.
Retentie en toekomstige execution-copies zijn vervolgontwerp. Geen approvals
of operationele routes worden hiervoor versoepeld.

## Vertrouwensvoorwaarden en geaccepteerde restrisico’s

Bevoegde publiceerders beheren de centrale share. Root beheert de lokale
installatie, trust anchor en stagingopslag. De productie-sudo-configuratie
filtert de testmodusvariabelen. De Linux-acceptatie moet die grens bevestigen.

De geverifieerde ZIP en de uitgepakte media gebruiken beide lokale opslag.
Mislukte kopieën en kandidaten worden bewaard voor diagnose. De DBA plant
staging binnen beschikbare opslag en houdt rekening met handmatige retentie.
Acties die een conflicterende medialock nodig hebben, kunnen tijdens
staging tijdelijk blokkeren. Bij stroomverlies is de rename geen volledige
filesystemtransactie. Hergebruik vereist volledige verificatie.

## Test-driven ontwikkeling en lokale resultaten

Eerste red-run: 11 testmethoden; 13 error-events (inclusief subtests) wegens
ontbrekende validator/stagingfuncties, 1 pass, 1 Linux-skip. Daarna green.
Een aanvullende regressietest voor `operational:0` gaf aantoonbaar 1 failure;
na exacte bytevergelijking slaagt deze test. Windows-CRLF in de synthetische
metadatafixture is gecorrigeerd naar expliciete UTF-8/LF-bytes.

In de reviewcorrectie reproduceerde de Windows-test met de echte signatuur de
ontbrekende leeslimiet. De nieuwe tests voor kopieerbegrenzing en publicatie
faalden eveneens vóór de correcties. Alle vier slagen na de correcties.

Lokale Windows/Python 3.12-resultaten na de reviewcorrecties:

| Suite | Totaal | Geslaagd | Skips | Failures/errors |
|---|---:|---:|---:|---:|
| MRP-contracten | 31 | 30 | 1 | 0 |
| MRP-artifactbuilder | 13 | 9 | 4 | 0 |
| MRP-staging | 31 | 23 | 8 | 0 |
| Totaal | 75 | 62 | 13 | 0 |

De JSON Schema-skip betreft ontbrekende lokale optionele testtooling; vier
builder-skips betreffen Linux/POSIX/signing. Acht staging-skips betreffen zeven
volledige Linux-helperintegraties en één fcntl-locktest. Windows-inhoudstests
mocken expliciet de bestaande POSIX stable-stat I/O-primitieven; sommige
gerichte bindingtests mocken signatures/rechten. Die tests bewijzen inhoudelijke
bindings, niet POSIX-installatie, echte signing of rootveiligheid.

De Linux-helpertests gebruiken twee bestaande synthetische MRP-contracten voor
pure checks en een tweede synthetische MRP voor echte signing/staging. Zij maken
uitsluitend disposable testkeys, vereisen non-root en testen de daadwerkelijke
launcher onder -I, idempotentie, signature/ZIP/tree-tamper, behoud incoming,
modulepermissions, argumentgrenzen en lockcontention. Root-mode wordt overgeslagen.

Statische Python 3.6 syntax/API-controle: PASS voor gewijzigde productiemodules
en de nieuwe stagingtest. Python 3.6.8-runtimevalidatie blijft open.
WSL Ubuntu: `Wsl/E_ACCESSDENIED`; niet omzeild. Git Bash: sandboxfout
`NtCreateDirectoryObject ... 0xC0000022`; daarom geen bash -n-resultaat.
ShellCheck is lokaal niet beschikbaar. Root/bootstrap/visudo/sudo-autorisatie
zijn niet uitgevoerd. Geen toegang tot werkservers of Oracle-commando's.

De onafhankelijke Ubuntu-validatie vóór deze moduscorrectie gaf 21/22 suites
groen. Alle bestaande regressies slaagden. De MRP-stagingsuite gaf 28/31 groen.
De drie mislukte tests bereikten dezelfde cross-parent rename en kregen
`EACCES` bij directorymodus `0550`. De onderliggende rename is door de
opdrachtgever afzonderlijk met `0750` gereproduceerd.

## Ubuntu/WSL-validatie na de permissiecorrectie op 18 december 2026

Als gewone gebruiker zijn 21/22 suites uitgevoerd en geslaagd. De 1.217
uitgevoerde tests hadden 0 failures en 0 skips. De 65 tests van
`run_bootstrap_tests.sh` vereisen rootrechten en zijn niet uitgevoerd.

Alle 31 stagingtests slaagden, inclusief de drie eerder getroffen tests
`test_modified_tree_rejected`, `test_module_permissions_and_injection` en
`test_signed_stage_idempotent_and_inactive`. De laatste bevestigde publicatie,
hergebruik en verificatie met directorymodus `0750`, de verwachte testgebruiker
en groep en modus `0440` voor de reguliere fixturebestanden.

De run gebruikte Python 3.10.12 en jsonschema 4.26.0. De statische Python
3.6-controle, Bash-syntaxcontrole en ShellCheck 0.8.0 slaagden. Voor herhaling
gebruikt de testomgeving `PATH=/home/stefan/venvs/opg-test/bin:/usr/bin:/bin`
en `PYTHONDONTWRITEBYTECODE=1`. De lokale runmap `reports/mrp03-vJ8yXG/`
bevat de opdrachten, omgevingsgegevens, invoerhashes en logs per suite.
De invoerhashes betreffen de versie vóór deze documentatie-update.

## Openstaande acceptatievoorwaarden en herhaling

Op de geïsoleerde native Linux-testclone, met LF en bestaande executable bits:

```bash
python3 -B project/tests/run_mrp_staging_tests.py
python3 -B project/tests/run_mrp_contract_tests.py
python3 -B project/tests/run_mrp_artifact_builder_tests.py
python3 -B project/tests/check_python36_compat.py \
  oem-tasks/opg_manifest_contracts.py oem-tasks/opg_media_stage_root.py \
  oem-tasks/opg_build_artifact_manifest.py
bash -n oem-tasks/opg_media_stage_root.sh
bash -n oem-tasks/opg_bootstrap_host.sh
bash -n oem-tasks/opg_prepare_host.sh
shellcheck oem-tasks/opg_media_stage_root.sh oem-tasks/opg_bootstrap_host.sh \
  oem-tasks/opg_prepare_host.sh
```

Voer daarnaast de twee regressielussen voor de overige 18 suites uit volgens
OPG_MRP_02_CONTRACTS.md. De extra buildertest en 31 stagingtests brengen
de oorspronkelijke baseline van 1.250 op 1.282 tests.

Voor productieacceptatie op Oracle Linux moet een bevoegde reviewer in een
geïsoleerde omgeving de 65 bootstraptests uitvoeren en de volgende controles afronden.
Controleer bootstrap-readiness, visudo-validatie, daadwerkelijke sudo-argumentgrenzen,
root:oinstall-eigendom en weigering van schrijven als Oracle, named/default ACL,
symlink/hardlink- en racecontroles, lage ruimte/inodes en onderbroken publicatie.
Geen van deze procedures geeft AI toestemming voor root of Oracle-toegang.

Acceptatie vereist geen regressie op 1.250, nieuwe tests groen, geen onverwachte
skips, ongewijzigde legacy output, en ongewijzigde pointers/approvals/state.
Echte Python 3.6.8-runtimevalidatie blijft een productieacceptatiepunt.
De huidige levering is reviewbaar maar bewijst deze acceptatiepunten nog niet.
