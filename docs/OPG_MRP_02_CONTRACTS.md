# OPG-MRP-02: offline contractlaag

**Status per 18 november 2026: ontwikkeltechnisch afgerond; niet productiegereed.**
De onafhankelijke Ubuntu/WSL-validatie is vastgelegd in het afsluitende hoofdstuk.

Deze wijziging voegt uitsluitend contracten, pure parsers, een offline
artifactbuilder en expliciete signer-blokkades toe. MRP kan hiermee niet via
OPG worden gestaged, geactiveerd, goedgekeurd of uitgevoerd. Een ondertekend
artifactmanifest is geen runapproval. De actieve patchengine blijft ongewijzigd.

## Versies en backwards compatibility

| Contract | Bestaand operationeel | Nieuw, uitsluitend offline |
|---|---|---|
| Artifact | integer `schema_version: 1`, RU/OJVM/OPatch | integer `schema_version: 2`, `patch_mode: MRP` |
| Run | bestaande v1/v2-readers, PLAN schrijft v2 | integer `schema_version: 3` |
| OEM-context | string `schema_version: "1"` | integer `schema_version: 2` |

De bestaande `artifact_manifest.schema.json`, RU/OJVM-CLI, manifestvelden en
`ARTIFACT_MANIFEST`-output blijven behouden. Oude standalone builders hebben
voor de RU/OJVM-route geen nieuwe module nodig. Bestaande signed documenten
worden niet herschreven of automatisch naar een nieuwe versie geconverteerd.
De nieuwe run/contextvalidators behandelen alleen de nieuwe offline versies;
legacy runtime-readers blijven verantwoordelijk voor hun bestaande contracten.

Nieuwe patch-IDs zijn strings van 6–10 cijfers, overeenkomstig de huidige
OEM-runtime. Nieuwe cyclenamen volgen `[A-Z][A-Z0-9_-]{2,31}`. De bredere
legacy buildergrenzen (6–12 cijfers, bredere cyclenaam) blijven voor v1 intact.
Onbekende versies, boolean-versies, dubbele JSON-sleutels (ook genest), extra
velden, ontbrekende velden, niet-finite getallen en verkeerde typen worden
geweigerd. Documenten zijn maximaal 1 MiB. Timestamps zijn geldige canonical
UTC-tijden. Geen nieuwe runtime-package dependency.

## Metadata en evidence

Artifact v2 bevat naast cycle/tijd/hashformaat:

- `patch_mode`: uitsluitend `MRP`; geen impliciete modusdetectie;
- `baseline`: exacte `db_ru_patch_id` en `ojvm_patch_id`;
- `mrp`: bundle `patch_id`, Oracle-19c `version` en unieke `subpatch_ids`;
- `opatch_min_version`: ondergrens, geen upgradeopdracht of OPatch-artifact;
- `artifacts.mrp`: bundle-ID, ZIP-bestandsnaam, grootte en SHA256;
- `sql_patch_set`: `status`, `source`, `evidence_sha256` en `patch_ids`;
- `patch_metadata`: de beoordeelde metadata als exacte UTF-8 `content` en `sha256`.

Bundle, baseline en subpatch-identiteiten mogen niet overlappen. Run v3 bevat
een afzonderlijke `binary_patch_ids`-set die exact de MRP-subpatchset dekt.
De aanvullende SQL-set is onafhankelijk van de binaryset. SQL-IDs hoeven geen
binary-subpatch-IDs te zijn. Beide sets worden afzonderlijk aan dezelfde
beoordeelde patchmetadata gebonden.
De vereiste RU/OJVM SQL-baseline is daarmee niet vervangen.

`sql_patch_set.status` moet `KNOWN` zijn en `source` moet `REVIEWED_METADATA`
zijn. Een lege generieke SQL-set is alleen toegestaan als de beoordeelde
metadata deze expliciet vermeldt. `OBSERVED_DATAPATCH` wordt als generieke
classificatiebron geweigerd, ook bij een lege set.

De evidencehash wordt daadwerkelijk berekend over `content.encode('utf-8')`,
zonder whitespace-/newline-normalisatie of JSON-reserialisatie. De ingebedde
metadata wordt strikt geparseerd: kind `REVIEWED_PATCH_METADATA`, MRP-ID/versie,
baseline, onafhankelijke binary-/SQL-IDs, `review_reference` en `reviewed_by`
zijn verplicht en worden vergeleken met het buitenste contract.
`sql_patch_set.evidence_sha256` moet exact deze metadatahash zijn. Geen losse
hash zonder inhoud, geen impliciete SQL-classificatie. De builder valideert
ook deze binding vóór schrijven/signing. Een reviewerlabel bewijst op zichzelf
geen inhoudelijke juistheid; de bestaande vertrouwde signer/reviewprocedure
blijft vereist. Ondertekening van het artifact bindt de ingesloten metadata.

Omgevingsspecifieke observaties staan uitsluitend in run-v3 `sql_observation`
(`null` of een object met kind `DATAPATCH_OBSERVATION`, host, home, tijd en
gehashte evidencecontent). Host/home moeten bij de run horen en de byteshash
wordt geverifieerd. De inhoud wordt bewaard, niet gebruikt om de generieke
SQL-classificatie af te leiden. Een lege datapatch-queue ontslaat een nieuwe
run nooit van datapatch of verse SQL-validatie.

Run v3 behoudt afzonderlijke hashes voor artifact/signing-key, oratab,
recoverymanifest, maintenance-window, approval-key, registrycomponenten en
databasebaseline. Het bevat daarnaast een MRP-treehash, databaseaantal en
vaste baselinebestandsnamen. De gemeten OPatch-versie mag niet lager zijn dan
het minimum. Het versiecontract autoriseert geen uitvoering.

Run v3 bevat daarnaast `binary_plan` met:

- `inventory`: geobserveerde inventorysnapshot als exacte content en SHA256;
- `already_present`: verwachte subpatches die al in die inventory staan;
- `to_apply`: exact de ontbrekende verwachte subpatches;
- `protected_baseline`: exact de vereiste RU en OJVM, beide aanwezig;
- `expected_inventory_delta`: `added` gelijk aan `to_apply`, `removed` leeg.

De inventorycontent is een strikt JSON-document met `hostname`, `oracle_home`
en unieke `patch_ids`. De snapshotbytes, targetbinding en alle afgeleide sets
worden gecontroleerd. Dit is een genormaliseerde, door de toekomstige caller
betrouwbaar te verzamelen snapshot; de contractlaag doet geen Oracle-discovery.
Geen of alle subpatches aanwezig is toegestaan; gedeeltelijke aanwezigheid
blokkeert. Iedere verwachte verwijdering, waaronder subsetverwijdering,
blokkeert. Ook bij alle subpatches aanwezig worden geen uitvoeringsstappen
geactiveerd of datapatchverplichtingen verwijderd.

Context v2 bindt run, host, SID, home, cycle, baseline, MRP, OPatch-minimum,
artifacthash, configpad, window en aanmaaktijd. `validate_binding` vergelijkt
de drie contracten, inclusief SHA256 van de originele artifactbytes. Een
andere JSON-serialisatie krijgt terecht een andere hash. Signaturevalidatie
blijft een afzonderlijke verplichting; de pure parser verifieert geen key.

De drie JSON Schemas beschrijven structuur en typen. De Python-validator
controleert bovendien veldoverschrijdende set-/ID-bindingen, tijdconsistentie
en OPatch-versievergelijking. Alleen JSON Schema-validatie is dus onvoldoende.

## Pure OPatch-reportparser

`parse_opatch_report(report, exit_code, expected_subpatch_ids, inventory_patch_ids)`
voert geen commando uit. De inventoryparameter moet uit afzonderlijk betrouwbaar
gelezen inventory komen; `None` staat voor ontbrekende/ambigue evidence.

De geanonimiseerde volledige praktijkreferentiefixture staat in
`project/tests/fixtures/mrp_duplicate_report.txt`. De tekst is gebaseerd op de
aangeleverde volledige OPatch-uitvoer inclusief header; de paden zijn
geanonimiseerd. Shellprompt, shellcommando en `EXITCODE`-regel zijn verwijderd.
De fixture is testinput, geen nieuwe operationele evidence; de parser opent
geen logpad. De tweede MRP/reportvariant is expliciet synthetisch.

De parser accepteert de bekende volledige header of alleen de bekende body.
Header-versies en herhaalde loglocaties moeten intern consistent zijn. De
afzonderlijke exitcode is leidend; een legacy shellmarker is optioneel en mag
niet daarmee conflicteren. Er zijn geen vaste datum-, home-, lognaam- of
patch-ID-waarden en geen vast aantal subpatches.

Alleen de bekende warningvorm met exitcode 0, exact de verwachte
duplicatepatchset en volledige aanwezigheid daarvan in de inventory geeft
`DUPLICATES_CONFIRMED`. `installation_proven` blijft altijd `false`.
Een gedeeltelijke inventory geeft `BLOCKED`. Ontbrekende, dubbele of
inconsistente inventory, afwijkende patchsets en onbekende report/warningvormen
geven `UNKNOWN`; een niet-nul-exitcode geeft `BLOCKED`. Een normale installatie-
of andere OPatch-reportvorm wordt in deze fase niet als succes geclassificeerd.
Er is geen praktische partial-presence-validatie geclaimd.

## Offline builder en vertrouwde installatie

Installeer voor de nieuwe route beide bestanden naast elkaar in dezelfde
vertrouwde signer-bin-directory:

- `opg_build_artifact_manifest.py`;
- `opg_manifest_contracts.py`.

De module wordt via het exacte aangrenzende pad als source geladen, ook onder
Python `-I`. Geen CWD/PYTHONPATH-fallback en geen import van gecachete bytecode.
De POSIX-keten moet reguliere directories zonder symlinks bevatten, eigendom
van root of de uitvoerende signer, zonder group/world-write. Een root-owned
sticky ancestor is toegestaan voor geïsoleerde testinstallaties. De module
moet regulier zijn, geen hardlink en stabiel blijven tijdens lezen. Een
ontbrekende/onveilige module blokkeert de nieuwe route.

Windows-tests controleren paden, inhoud en isolatie, maar bewijzen geen POSIX
ownership/modebeleid. Windows `lstat`/`fstat` kunnen een verschillende `ctime`
rapporteren; uitsluitend op POSIX is ook die timestamp onderdeel van de
stabiliteitsvergelijking. De POSIX-controles zijn niet versoepeld.

Nieuwe CLI, uitsluitend met beoordeelde offline input:

```bash
python3 -I /trusted/bin/opg_build_artifact_manifest.py \
  --cycle NOV2026 --mrp-contract /offline/reviewed-artifact-v2.json \
  --mrp-zip /offline/bundle.zip --validate-only
```

Deze opdracht schrijft niets en geeft `ARTIFACT_CONTRACT|status=VALID|operational=false`.
Voor een offline artifactsignature vervangt de beheerder `--validate-only` door
de bestaande `--private-key` en `--output-dir`-opties. De builder verifieert
naam/grootte/hash tegen de input, inspecteert ZIP CRC, paden, types en de
subpatchdirectoryset en herhasht daarna. Alleen een ZIP met bundle-root en de
exacte opgegeven numerieke subpatchdirectories wordt ondersteund. Er wordt
niets uitgepakt en geen OPatch gestart. Dit bewijst geen Oracle-herkomst of
semantische correctheid van patchmetadata. Gemengde RU/OJVM/OPatch-opties worden
geweigerd. Bestaande output wordt niet overschreven. Bij mislukte MRP-signing
blijft beschikbare gedeeltelijke output behouden voor onderzoek.

De builder schrijft geen `opg_cycle.conf`, `.opg-prepared`, `active_cycle` of
runapproval. `opg_prepare_cycle` accepteert uitsluitend artifact-v1, ook als
een aangeboden v2 correct ondertekend is. De pending-signer accepteert alleen
legacy run-v1/v2 zonder nieuwe MRP-velden; unsupported contracten blijven
`UNKNOWN` en komen niet in de batchapprovalselectie. Ook een oppervlakkig naar
v1/v2 teruggezet versienummer met MRP-velden wordt geweigerd.
De externe single-run signer is niet gewijzigd of gevalideerd: deze wijziging
geeft die externe tool geen MRP-ondersteuning of nieuwe autorisatie.

## Vastgelegd toekomstig MVP-beleid; niet uitgevoerd in deze fase

- Oracle 19c, offline single-instance, non-CDB en CDB/PDB; meerdere actieve
  databases per home. RAC, ASM, SEHA en Data Guard blijven uitgesloten.
- Exacte RU en OJVM en een geldige SQL-baseline zijn verplicht. De exacte OJVM
  is organisatiebeleid, geen hier beweerde algemene Oracle-MRP-voorwaarde.
- OPatch onder minimum en oorspronkelijk gestopte databases blokkeren;
  geen automatische upgrade en geen tijdelijk starten van die databases.
- Geen subpatches aanwezig: toekomstige normale installatie. Alle aanwezig:
  toekomstige binaryactie overslaan, maar datapatch en validatie blijven verplicht.
  Gedeeltelijke aanwezigheid en verwachte subsetverwijdering blokkeren.
- Onbekende SQL-classificatie blokkeert, ambigue inventory blijft UNKNOWN.
- Gedeeltelijk mislukte binaries en onverwachte inventorywijziging vereisen
  handmatige interventie; geen automatische retry, rollback of subsetvervanging.
- Datapatch per toegelaten database, con_id-bewuste SQL-validatie en herstel van
  PDB-states blijven toekomstige uitvoeringsverplichtingen.

De contractlaag implementeert geen van deze uitvoeringsacties. Referentiepatch-IDs
komen uitsluitend voor in tests/fixtures, niet in de productiecode of schema's.

## Validatie en handmatige Ubuntu-controles

Historische red/green-resultaten van de eerste implementatie op Windows Python 3.12
(vóór de onderstaande reviewcorrecties):

- Eerste contracttests: 8 verwachte importfouten wegens ontbrekende module.
- Standalone builder: verwachte failure op de nieuwe CLI, daarna groen.
- Twee pure signer-gates: verwachte failures wegens ontbrekende gates, daarna groen.
- ZIP-traversaltest: verwachte failure bij correct gehashte onveilige ZIP, daarna groen.
- Cross-contractbinding: verwachte failure wegens ontbrekende functie, daarna groen.
- Eindstand contracttests: 23 tests, 22 geslaagd, 1 optionele JSON Schema-test overgeslagen.
- Eindstand buildertests: 11 tests, 7 geslaagd, 4 Linux-tests overgeslagen.
- Statische Python 3.6 syntax/API-controle van de drie Python-productiebestanden: PASS.

De lokale legacy-buildertest gebruikt een expliciet gemockte signature en
bewijst uitsluitend CLI/serialisatiecompatibiliteit. Echte cryptografische
tampertests gebruiken disposable RSA-testkeys en zijn alleen onder Linux
uitvoerbaar. Er zijn geen echte keys of operationele evidence gelezen.

WSL gaf vanuit Codex `Wsl/E_ACCESSDENIED`. Geen escalatie of omzeiling geprobeerd.
De aangeleverde baseline (1196/0) is niet opnieuw bevestigd voor deze wijziging.
POSIX ownership/symlinks, echte signing, de Linux-signergates, regressies,
`bash -n` en ShellCheck moeten onder Ubuntu nog worden uitgevoerd.

Breng eerst uitsluitend de reviewdiff plus nieuwe bestanden over naar de
ontwikkelclone `/home/stefan/source/oracle-patch-guard-mrp`; voer niets uit op
een oude ongewijzigde baseline. Behoud Git executable bits, gebruik LF voor
shellbestanden en controleer daar `git diff --check` en `git diff --summary`.
Nieuwe tests worden expliciet via `python3` gestart; de companion hoeft geen
executable bit te krijgen. Verander geen echte configuratie voor tests.

Vanuit die bijgewerkte repositoryroot, zonder sudo:

```bash
python3 -B project/tests/run_mrp_contract_tests.py
python3 -B project/tests/run_mrp_artifact_builder_tests.py
python3 -B project/tests/check_python36_compat.py \
  oem-tasks/opg_manifest_contracts.py oem-tasks/opg_build_artifact_manifest.py \
  signer/opg_prepare_cycle.py
bash -n signer/opg_list_pending.sh
bash -n project/tests/run_signer_pending_tests.sh
bash -n project/tests/run_release_layout_tests.sh
shellcheck signer/opg_list_pending.sh project/tests/run_signer_pending_tests.sh \
  project/tests/run_release_layout_tests.sh
```

De optionele JSON Schema-crosscheck vereist een beschikbare `jsonschema`-module
met Draft202012Validator; ontbreken daarvan wordt expliciet als skip gemeld.
Dit is geen productiedependency. Statische compatibiliteit vervangt geen echte
Python 3.6.8-runtimecontrole.

Voer daarnaast de bestaande niet-root regressies uit:

```bash
for suite in run_tests run_open_checks_tests run_pilot05b_tests \
  run_oem14_approval_tests run_oem_wrapper_tests run_release_layout_tests \
  run_media_lock_fd_tests run_pilot07_tests run_signer_pending_tests \
  run_signer_batch_tests run_completion_publication_tests; do
  bash "project/tests/${suite}.sh" || break
done
for suite in run_prepare_cycle_tests run_resume_approval_tests \
  run_database_baseline_tests run_pdb_validation_order_tests run_state_write_tests \
  run_sqlpatch_action_tests run_blackout_tests; do
  python3 -B "project/tests/${suite}.py" || break
done
```

Bewaar failures en onderzoek ze vóór verdere stappen. De root-bootstraptest
`run_bootstrap_tests.sh` en de daardoor aangeroepen bootstrap-readiness-test
zijn voor deze AI-opdracht uitgesloten. Geen real-Oracle acceptatie uitvoeren.

## Wijzigingsgrens

Gewijzigd: artifactbuilder, cycle-signer, pending-signer, prepare-cycle-tests,
pending-tests en release-layout-tests. Nieuw: drie schemas, één pure module,
twee testsuites, één geanonimiseerde reportfixture en dit document.
De fixture is de enige extra bestandslocatie ten opzichte van de aanvankelijke
architectuurlijst, nodig voor de expliciet aangeleverde warning.

Geen wijzigingen aan core, OEM-router/contexthelper, staging, datapatch, resume,
state machine, bestaande documentatie, externe signer of operationele configuratie.
Geen commit, push of pull request. Bij de eerdere oplevering stonden technische
review en Linux-validatie nog open; de ontwikkeltechnische afronding is hieronder
vastgelegd.

## Reviewcorrecties OPG-MRP-02

De vier reviewbevindingen zijn binnen dezelfde 14 bestanden verwerkt. De
nieuwe tests zijn eerst uitgevoerd: zeven reviewtests leverden twee failures,
vier errors en één pass op. De positieve tests faalden op de ontbrekende
contractvelden/headerondersteuning; de bestaande subset-aanname is verwijderd.
Na implementatie zijn alle zeven groen. Daarna zijn tweede-MRP builder/report-
varianten en aanvullende tamper-/bindingscontroles toegevoegd.

Historische lokale Codex-resultaten, voorafgaand aan de onafhankelijke validatie:

- Contracttests: 31 tests, 30 geslaagd, 1 optionele JSON Schema-skip.
- Buildertests: 12 tests, 8 geslaagd, 4 Linux-skips.
- Totaal: 38 geslaagd, 0 failures/errors, 5 expliciete skips.
- Statische Python 3.6 syntax/API-check: PASS; echte Python 3.6.8 niet uitgevoerd.
- WSL blijft `Wsl/E_ACCESSDENIED`; geen sandboxomzeiling of nieuwe dependency.

De bovenstaande Ubuntu-commando's blijven van toepassing. De Linux-regressies,
POSIX-installatiechecks, echte signing/tampertests en optionele JSON Schema-
validatie zijn lokaal niet alsnog bewezen. De externe signer en actieve engine
zijn niet aangepast. Een betrouwbaar verzamelde inventory en inhoudelijk
beoordeelde generieke patchmetadata blijven noodzakelijke inputs; checksums
bewijzen inhoudsbinding, geen herkomst of inhoudelijke juistheid.

## Ontwikkeltechnische afronding en onafhankelijke Ubuntu/WSL-validatie

Op 18 november 2026 is de onafhankelijk uitgevoerde Ubuntu/WSL-validatie door
de opdrachtgever aangeleverd. Onderstaande resultaten zijn daarvan de
registratie; deze controles zijn niet opnieuw vanuit Codex uitgevoerd.

| Controle | Resultaat |
|---|---|
| Oorspronkelijke baseline | 1.196 tests |
| Nieuwe ontwikkelbaseline | 1.250 tests (+54) |
| Testsuites | 21/21 geslaagd |
| Failures | 0 |
| Skips | 0 |
| JSON Schema-validatie | Geslaagd met jsonschema 4.26.0 |
| Statische Python 3.6-compatibiliteitscontrole | Geslaagd |

`jsonschema 3.2.0` voldoet niet voor de Draft 2020-12-test: deze versie biedt
niet de vereiste `Draft202012Validator`. Voor deze onafhankelijke validatie is
`jsonschema 4.26.0` gebruikt. Dit betreft testtooling, geen nieuwe
productieafhankelijkheid.

De eerdere lokale Codex-skips en WSL-toegangsbeperking blijven hierboven als
historische testregistratie behouden. Zij zijn niet de uitkomst van deze
onafhankelijke validatie: die is afgerond met nul failures en nul skips.

OPG-MRP-02 is hiermee **ontwikkeltechnisch afgerond**, maar **niet
productiegereed**. Daadwerkelijke **Python 3.6.8-runtimevalidatie blijft een
openstaand productieacceptatiepunt**; de geslaagde statische controle vervangt
die runtimevalidatie niet. De ontwikkeltestresultaten vormen geen verklaring
van operationele of productiegeschiktheid.

De scope blijft uitsluitend de offline contractlaag. MRP-uitvoering wordt
hiermee niet mogelijk gemaakt; patchengine, staging, datapatch en state machine
blijven ongewijzigd. OPG-MRP-03 is niet gestart. Deze afronding wijzigt alleen
dit document; er is geen commit of push gemaakt.
