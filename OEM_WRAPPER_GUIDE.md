# Oracle Patch Guard OEM-wrapper

## Ontwerpregel

OEM kiest alleen de target(s) en de fase; Patch Guard bepaalt veilig de rest uit gevalideerde context.

`${OPG_ROOT}/current/oem-tasks/opg_oem.sh` bevat geen patch-, approval- of state-machinebeslissingen. Het script doet uitsluitend:

1. centrale cyclemetadata defensief lezen;
2. precies één actief database/SID/Oracle-Home-paar ontdekken;
3. een atomische, rungebonden hostcontext via een strikt begrensde root-helper maken of valideren;
4. de bestaande scripts met afgeleide argumenten aanroepen.

De bestaande lange OEM-commands blijven bruikbaar als fallback.

De wrapper en alle OEM-runtimehelpers komen uit dezelfde actieve release:

- `current/oem-tasks/opg_prepare_host.sh`
- `current/oem-tasks/opg_create_window.sh`
- `current/oem-tasks/opg_assess_task.sh`
- `current/oem-tasks/opg_stage_approval.sh`
- `current/oem-tasks/opg_blackout.py`
- `current/project/patchGD_guard.sh`
- `current/project/oem_apply.sh`

De release bevat deze helpers zelf. Ontbreken geeft fail-closed
`BLOCKED|ROUTING`; er is geen fallback naar `${OPG_ROOT}/oem-tasks`.

`current` wijst naar één immutable release-directory. Hostconfig staat in
`/etc/oracle-patch-guard`, centrale operationele configuratie in
`${OPG_ROOT}/config`, approvals en centrale evidence in de gelijknamige
persistente directories buiten `current`. Lokale context staat in
`/var/lib/oracle-patch-guard` en run-evidence in
`/var/log/oracle-patch-guard/<RUN_ID>`.

## Fresh-host installatiecontract

De volgorde op een ondersteunde, correct geconfigureerde Oracle-host is:

```text
BOOTSTRAP -> STAGE_MEDIA -> PRECHECK -> NEW-RUN -> PREPARE
          -> CREATE-WINDOW -> ASSESS -> PLAN -> STAGE
```

BOOTSTRAP draait als root vóór de lifecycle-neutrale readinessstappen. PRECHECK
roept PREPARE niet aan, installeert niets en wijzigt geen Oracle- of actieve
lifecycle-state; uitsluitend zijn eigen PRECHECK-evidence wordt geschreven.

Maak de immutable release uit een schoon Git-commit, bijvoorbeeld met
`git archive --format=tar HEAD | tar -xf - -C "$RELEASE"`, en activeer `current`.
Beheer daarnaast drie reguliere, niet group/world-writable centrale bestanden:

- `${OPG_ROOT}/config/patchGD_guard.conf`: volledige siteconfiguratie;
- `${OPG_ROOT}/config/approval_public.pem`: geldige publieke sleutel;
- `${OPG_ROOT}/config/oracle_home_rebuild.md`: niet-lege, door de site goedgekeurde herstelprocedure.

Roep de installer als root aan; geef bij een andere deploymentroot het
current-pad expliciet mee:

```bash
OPG_BOOTSTRAP_BASE="${OPG_ROOT}/current" \
  bash "${OPG_ROOT}/current/oem-tasks/opg_bootstrap_host.sh"
```

Bootstrap installeert of valideert:

| Object | Productie-owner en mode |
| --- | --- |
| `/etc/oracle-patch-guard` | `root:root 0755` |
| Config, public key en herstelprocedure in die directory | `root:oinstall 0640`, atomische vervanging per bestand |
| Context/media shellhelpers onder `/usr/local/sbin`, media-engine onder `/usr/local/libexec` | `root:root 0755`, gecontroleerde hashes |
| Meegeleverd begrensd sudoers-fragment | `root:root 0440`, `visudo -cf` vóór activatie |
| `/var/lib/oracle-patch-guard` en `stage-cleanup` | `root:oinstall 0750`; geen `current_run.json` aangemaakt |
| Geconfigureerde `RUN_ROOT` | `oracle:oinstall 0750` |
| Geconfigureerde `LOCK_ROOT` | `root:oinstall 2770` |
| Stageroot `/var/lib/oracle-patch-guard/stage`, `.locks`, `incoming`, `ready`, `purging` | `root:oinstall 0750` |
| Bestaande legacy-inrichting `/u01/stage` en `/u01/stage/oracle-patch-guard` | Respectievelijk `root:root 0755` en `root:oinstall 0750`, alleen bij een veilige volledige padketen |
| `.locks/media-stage.lock` | `root:oinstall 0640` |

De Oracle-gebruiker/groep moeten al bestaan. De legacy-stage vereist ook
een bestaande veilige `/u01`. Bootstrap controleert
Bash, Python 3.6+ met standaardmodules, OpenSSL, sudo/visudo, flock, timeout,
unzip/zipinfo en de gebruikte reguliere filesystem/proces-tools. Hij installeert
geen OS-packages en repareert geen Oracle-configuratie. De centrale cyclepointer,
cycleconfig, ondertekende artifactmanifesten en patch-ZIPs moeten voor STAGE_MEDIA
beschikbaar zijn; media-validatie en extractie blijven bij de mediahelper.

Verplicht in de centrale config zijn `OPG_ROOT`, `APPROVAL_ROOT`, `PATCH_ROOT`,
`OPATCH_ROOT`, `RUN_ROOT`, `LOCK_ROOT`, `LOCAL_MEDIA_MODE=required`,
`LOCAL_STAGE_ROOT`, `MEDIA_STAGE_HELPER`, `APPROVAL_PUBLIC_KEY` en
`HOME_RECOVERY_PROCEDURE`. De laatste vaste lokale paden moeten overeenkomen met
bovenstaande installatiedoelen. Schrijf padwaarden letterlijk, zonder quotes of
shell-expansie; gebruik `KEY=VALUE` zonder spaties rond `=`.

Optionele hooks mogen leeg blijven. Een ingestelde hook moet al als executable
bestaan, bij voorkeur onder `${OPG_ROOT}/current/project/checks`. Voor de
meegeleverde RMAN-hook zijn de drie `EXPECTED_*` sitewaarden verplicht. Voor de
meegeleverde rebuild-hook zijn een leesbaar `RECOVERY_BASE_IMAGE` en geldige
`RECOVERY_BASE_IMAGE_SHA256`/`OPATCH_ZIP_SHA256` verplicht. Een ingestelde
maintenance-window-hook vereist het manifestpad; het rungebonden bestand zelf
wordt pas door CREATE-WINDOW gemaakt. Ontbrekende inhoudelijke readiness-evidence
kan PRECHECK nog steeds fail-closed als UNKNOWN/BLOCKED rapporteren.

De centrale config blijft autoritatief: er worden geen oude lokale waarden
teruggemengd. Afgewezen kandidaten vervangen de lokale config niet. Herhaal
bootstrap na correctie of deploymentwijzigingen; installeer niet tijdens een
actieve patchrun. Meerdere bestanden vormen geen atomische bundeltransactie:
na een installatiefout moet bootstrap succesvol worden herhaald vóór verdergaan.

PREPARE is daarna een read-only deploymentcontrole: hij vergelijkt centrale en
lokale config/key/procedure en releasehelpers, en controleert runtimepaden en
modes. Hij voert geen `sudo install` meer uit. Bij drift blokkeert hij en vraagt
om root-bootstrap. De bestaande OEM-wrapper blijft bij PREPARE de formele
runcontext maken/hergebruiken/valideren volgens de bestaande lifecycle-regels.

AIDE blijft een toekomstige operationele follow-up na installatie of Oracle
Home-mutatie volgens sitebeleid; deze wijziging automatiseert geen baseline-update.

### Configuratiekandidaat voor een afzonderlijke deploymentroot

Gebruik een nieuwe beheerde deploymentroot en een goedgekeurde siteconfig met
de beoogde media-, approval-, run- en lockpaden. Het releasegereedschap leidt
`OPG_ROOT` en de paden van meegeleverde checks af uit de gekozen deploymentroot.
Het selecteert `/var/lib/oracle-patch-guard/stage` voor de nieuwe deployment.
Externe hooks, overige sitepaden en veiligheidsinstellingen blijven uit het
invoerbestand komen. Valideer de kandidaat vóór publicatie. Voorbeeld voor
een beheerder die een nieuwe configdirectory inricht:

```bash
set -euo pipefail
# Bestaande waarden: ACCEPT_ROOT, RELEASE en APPROVED_SITE_CONFIG.
candidate=$(mktemp)
bash "$RELEASE/tools/opg_prepare_bootstrap_config.sh" \
  "$ACCEPT_ROOT" "$APPROVED_SITE_CONFIG" >"$candidate"
bash -n "$candidate"
install -d -o root -g oinstall -m 0750 "$ACCEPT_ROOT/config"
install -o root -g oinstall -m 0640 "$candidate" "$ACCEPT_ROOT/config/patchGD_guard.conf"
rm -- "$candidate"
```

Plaats de goedgekeurde publieke sleutel en herstelprocedure eveneens als
`root:oinstall 0640`. Plaats cycle- en hostbindingbestanden volgens hun bestaande
contract. BOOTSTRAP controleert vóór lokale installatie of `oracle` de
configdirectory kan doorlopen en de drie bronbestanden kan lezen, terwijl de
directory en bestanden door root worden beheerd. Publiceer of wijzig deze
bestanden alleen in de beoogde deploymentroot. `OPG_BOOTSTRAP_BASE` verplaatst
de vaste lokale installatiedoelen op de host niet.

De volledige padketen van `/` tot de gekozen stage moet uit echte,
root-owned directories bestaan zonder groeps- of wereldschrijfrechten.
Een door `oracle` beheerde `/u01` maakt het legacy-pad ongeschikt. Gebruik
op zo'n host de stage onder `/var/lib/oracle-patch-guard`. Controleer vóór
acceptatie de beschikbare ruimte en inodes (`df -Pk` en `df -Pi` op het
doelfilesystem). STAGE-MEDIA herhaalt de capaciteitscheck voor de ZIP's,
extractie en marge. Gebruik een lokaal filesystem met POSIX-permissies,
`flock`, atomische rename en fsync. Een beheerd lokaal mountpoint op het
vaste stagepad is mogelijk. Houd `incoming`, `ready` en `purging` op hetzelfde
filesystem en controleer SELinux Enforcing tijdens de hostacceptatie.

Het stagepad maakt deel uit van het ondertekende runmanifest. Behoud de
stageconfiguratie voor bestaande runs. Voor een installatie op het nieuwe
pad gebruik je een nieuwe run en staging vanuit de ondertekende bronmedia.
Behandel een bestaande, nog niet afgesloten context via de lifecyclebeheerder
voordat je op die host van stagepad wisselt.

### Run na een handmatige patch buiten OPG

Leg de afgebroken OPG-run en de handmatige uitvoering apart vast in het
change-dossier. Bewaar context, approvals en evidence van de OPG-run. Leg
binary-inventory, SQL-patchregistratie en de invalid-objectcontrole vast voordat
de handmatige uitvoering administratief wordt afgesloten. Gebruik geen OPG
`publish-completion` voor die uitvoering. Een geblokkeerde `approval-check` kan
de formele run op `03_PLAN_GENERATED` laten staan. `new-run` sluit die state niet
af. Leg een dergelijke context voor aan de lifecyclebeheerder en laat de run
staan zolang er geen goedgekeurde afsluitroute beschikbaar is.

### Privileged Active Home via BOOTSTRAP

De opt-in is `ACTIVE_HOME_INSPECTION_MODE=privileged` in de bestaande centrale
runtimeconfig van een deploymentroot. Gebruik de centrale productieroot
voorlopig met `local`. Test met een aparte acceptatieroot op dezelfde NFS-inrichting.
Alle hosts die dezelfde runtimeconfig gebruiken delen de modus. PREPARE vergelijkt
die config byte voor byte met de geïnstalleerde kopie.

Voor iedere privileged host levert de beheerder precies één canoniek homepad in
`config/hosts/<fqdn-in-kleine-letters>/active-home.conf`. Gebruik het
[voorbeeld](config/examples/active-home.conf). De hostbinding en privileged
releasebronnen moeten regulier, root-owned en beschermd tegen schrijven door
groep of others zijn. BOOTSTRAP valideert de eigenaar van de Oracle Home,
de primaire GID en de hostnamespaces bij PID 1. Een host zonder privileged
opt-in gebruikt de bestaande local-mode-procedure.

| Lokaal doel | Owner en mode |
| --- | --- |
| `/usr/local/sbin/opg_active_home_inspect` | `root:root 0755` |
| `/usr/local/libexec/oracle-patch-guard/opg_active_home.py` | `root:root 0644` |
| `/etc/oracle-patch-guard/active-home-inspect.json` | `root:root 0400` |
| `/etc/sudoers.d/oracle-patch-guard-active-home` | `root:root 0440` |

Onder Enforcing gebruikt BOOTSTRAP de SELinux-context die het hostbeleid
voor het doelpad voorschrijft. Bestaande bestanden moeten al dat label hebben.
De helper, scanner en sudoers van een handmatige installatie worden overgenomen
als bytes en metadata overeenkomen. BOOTSTRAP vernieuwt zo nodig de JSON met
actuele namespaces voor dezelfde UID, GID en home. Het valideert de sudoerskandidaat
tegen de volledige policy en de actieve policy na publicatie. Pas een geslaagde
`visibility` als Oracle-gebruiker met protocolversie 1 en bevestigde homebinding
maakt publicatie van de runtimeconfig mogelijk. Herhaal BOOTSTRAP na een reboot
als de mountnamespace is gewijzigd.

#### Acceptatie op SV2620535

Bereid een aparte NFS-acceptatieroot voor met een immutable build van de
kandidaat onder die root zijn `current` en de gebruikelijke config, sleutel en
herstelprocedure. Zet `ACTIVE_HOME_INSPECTION_MODE=privileged` uitsluitend in
de config van die acceptatieroot. Maak het hostfragment op de NFS-beheerzijde
als `root:root` met mode `0644` en het vastgestelde Oracle Home-pad. Gebruik een
onderhoudsperiode buiten patchruns en sudoers-onderhoud. Laat database en
listener online. Voer als hostbeheerder de volgende commando's uit nadat je
`ACCEPT_ROOT` en `ORACLE_HOME` voor deze acceptatie hebt ingesteld.

```bash
set -euo pipefail
: "${ACCEPT_ROOT:?aparte absolute NFS-acceptatieroot vereist}"
: "${ORACLE_HOME:?canonieke Oracle Home vereist}"
CENTRAL=/mnt/datadomain/software/patches/Linux/oracle-patch-guard
test "$(hostname -s | tr '[:lower:]' '[:upper:]')" = SV2620535
test "$(getenforce)" = Enforcing
test "$(realpath -e -- "$ORACLE_HOME")" = "$ORACLE_HOME"
central_current=$(realpath -e -- "$CENTRAL/current")
test "$(realpath -e -- "$ACCEPT_ROOT/current")" != "$central_current"
grep -Fx 'ACTIVE_HOME_INSPECTION_MODE=privileged' "$ACCEPT_ROOT/config/patchGD_guard.conf"
host_key=$( (hostname -f 2>/dev/null || hostname) | tr '[:upper:]' '[:lower:]')
grep -Fx "ACTIVE_HOME_ORACLE_HOME=$ORACLE_HOME" "$ACCEPT_ROOT/config/hosts/$host_key/active-home.conf"

RECOVERY=$(mktemp -d /var/tmp/opg-bootstrap-accept.XXXXXX)
printf 'Herstelkopie %s\n' "$RECOVERY"
for path in /etc/oracle-patch-guard/{patchGD_guard.conf,active-home-inspect.json,approval_public.pem,oracle_home_rebuild.md} \
  /etc/sudoers.d/oracle-patch-guard-{context,active-home} \
  /usr/local/sbin/{opg_active_home_inspect,opg_context_root.sh,opg_media_stage_root.sh} \
  /usr/local/libexec/{oracle-patch-guard/opg_active_home.py,opg_media_stage_root.py}; do
    test ! -L "$path"
    printf '%s\n' "$path" >>"$RECOVERY/targets"
    if test -e "$path"; then
        test -f "$path"
        cp -a --parents -- "$path" "$RECOVERY"
    fi
done

for attempt in 1 2; do
    OPG_BOOTSTRAP_BASE="$ACCEPT_ROOT/current" \
        /bin/bash "$ACCEPT_ROOT/current/oem-tasks/opg_bootstrap_host.sh" | tee "$RECOVERY/bootstrap-$attempt.log"
    grep -Fx 'OPG_BOOTSTRAP_RESULT|status=READY|exit_code=0' "$RECOVERY/bootstrap-$attempt.log"
done
/usr/sbin/visudo -c
runuser -u oracle -- /bin/bash "$ACCEPT_ROOT/current/oem-tasks/opg_prepare_host.sh"
runuser -u oracle -- /usr/bin/sudo -n -u root -- /usr/local/sbin/opg_active_home_inspect visibility
scan_rc=0
runuser -u oracle -- /usr/bin/sudo -n -u root -- /usr/local/sbin/opg_active_home_inspect scan || scan_rc=$?
test "$scan_rc" = 0 || test "$scan_rc" = 20
test "$(getenforce)" = Enforcing
test "$(realpath -e -- "$CENTRAL/current")" = "$central_current"
```

Verifieer dezelfde inspectie onder de echte OEM-context. Een scan met bewezen
gebruik kan daar `20` geven terwijl de database online is. In de tweede
BOOTSTRAP moeten identieke bestanden als `UNCHANGED` verschijnen.

#### Herstel na acceptatie of installatiefout

De bestaande runtimeconfig blijft actief totdat de helper is gevalideerd.
Bij een afgevangen installatiefout trekt BOOTSTRAP een nieuw toegevoegde sudoers
in en zet het een tijdens die poging vervangen JSON-policy terug. Herstel na een
onderbreking of om de acceptatie op te ruimen vanuit de genoteerde root-owned
herstelkopie. Gebruik een nog open root-sessie buiten patchruns.

```bash
: "${RECOVERY:?pad naar de genoteerde herstelkopie vereist}"
while IFS= read -r path; do
    if test -f "$RECOVERY$path"; then
        candidate=$(mktemp "${path%/*}/.opg-restore.XXXXXX")
        cp -a -- "$RECOVERY$path" "$candidate"
        mv -fT -- "$candidate" "$path"
    else
        rm -f -- "$path"
    fi
done <"$RECOVERY/targets"
/usr/sbin/visudo -c
test "$(getenforce)" = Enforcing
```

Controleer de teruggezette runtimeconfig en de eventuele bestaande privileged
inspectie. Corrigeer de oorzaak en herhaal daarna BOOTSTRAP indien gewenst.

## PRECHECK met historische COMPLETE-context

PRECHECK behoudt een bestaande, aantoonbaar COMPLETE-context als historie.
De wrapper valideert eerst completion en geeft uitsluitend aan PRECHECK de
historische `run_id` en `window_id` mee. Een verder geldig maar verlopen window
met exact die `run_id` en `change_id` geldt als historisch: window-readiness is
CONDITIONAL totdat CREATE-WINDOW een nieuw window maakt. Een geldig bestaand
actueel/toekomstig window wordt normaal gecontroleerd, ook als het nog een oude
runbinding heeft; PRECHECK valideert readiness, geen formele runautorisatie.
Afwijkende bindings, malformed/onveilige bestanden en dangling symlinks blijven
fail-closed. Niet-terminale context krijgt geen historische uitzondering.
ASSESS, PLAN en PREAPPLY behouden hun bestaande strikte controles.
PRECHECK maakt alleen eigen readiness-evidence met een PRECHECK-id, geen nieuwe
formele runcontext of window, en wijzigt/archiveert de historie niet.

## Centrale metadata

Plaats de actieve-cyclepointer als regulier, niet-symlink en niet group/world-writable bestand:

```text
/mnt/datadomain/software/patches/Linux/oracle-patch-guard/config/active_cycle
```

Dit is `${OPG_ROOT}/config/active_cycle` en nadrukkelijk niet
`current/config/active_cycle`. `current` selecteert de immutable softwarerelease;
`active_cycle` selecteert de operationele patchcycle.

Voorbeeldinhoud:

```text
APR2026
```

Plaats de metadata naast de RU/OJVM-directories:

```text
PATCH_ROOT/APR2026/opg_cycle.conf
```

Voor lokale immutable staging zijn exact deze keys vereist en toegestaan:

```text
PATCH_CYCLE
DB_RU_PATCH_ID
OJVM_PATCH_ID
OPATCH_VERSION
OPATCH_ZIP
DB_RU_ZIP
DB_RU_ZIP_SHA256
OJVM_ZIP
OJVM_ZIP_SHA256
OPATCH_ZIP_SHA256
ARTIFACT_MANIFEST
ARTIFACT_MANIFEST_SIG
```

Het bestand wordt nooit gesourcet. Voor APR2026 zijn de inhoudelijke waarden
`PATCH_CYCLE=APR2026`, `DB_RU_PATCH_ID=39034528`,
`OJVM_PATCH_ID=38906621` en `OPATCH_VERSION=12.2.0.1.52`.

De OPatch-versie moet uit `OPatch/version.txt` van de werkelijk gebruikte ZIP
worden gelezen en exact gelijk zijn in `opg_cycle.conf`,
`artifact_manifest.json` en de ZIP. Zie
[PATCH_CYCLE_GUIDE.md](PATCH_CYCLE_GUIDE.md) voor het volledige contract en de
signerprocedure.

De OPatch-ZIP wordt bewust gevalideerd onder de bestaande `OPATCH_ROOT` uit `/etc/oracle-patch-guard/patchGD_guard.conf`. Voor de bewezen Pilot05g-config is dat:

```text
/mnt/patch-share/oracle-patches/opatch/p6880880_190000_Linux-x86-64.zip
```

Dit behoudt de bestaande core-semantiek; de wrapper introduceert geen tweede OPatch-locatie.

Aanbevolen modes:

```bash
chown root:oinstall active_cycle opg_cycle.conf
chmod 0640 active_cycle opg_cycle.conf
```

## OEM Agent blackouts

De optionele `blackout-start` / `blackout-stop --run-id RUN_ID` acties blijven
Host-based orchestration. Default blijft `OEM_BLACKOUT_MODE=disabled`.
Zie [installatie, runbinding, cleanup en praktijktest](docs/BLACKOUT_ORCHESTRATION.md).
Bij `required` gebruikt APPLY expliciet `apply --run-id RUN_ID` en controleert
de eigen blackout voordat de bestaande patchflow wordt aangeroepen.

## Target discovery

Productiediscovery gebruikt `/etc/oratab` of het daarin via de vertrouwde lokale config aangewezen bestand. Een entry telt alleen mee wanneer:

- SID, autostartflag en absoluut Oracle-Homepad valide zijn;
- SID geen ASM-entry is en het pad geen Grid-home is;
- de home een uitvoerbare `bin/oracle` bevat en zelf geen symlink is;
- een actieve `ora_pmon_<SID>` exact uit `<ORACLE_HOME>/bin/oracle` draait.

Nul of meer dan één kandidaat geeft `BLOCKED`. Er wordt nooit op volgorde, directorydatum of eerste match gekozen.

## Run-context

In de normale operationele flow maakt `new-run` atomisch de nieuwe formele
RUN_ID/context of hergebruikt deze stap een exact passende bestaande context:

```text
/var/lib/oracle-patch-guard/current_run.json
```

Productiemodes zijn directory `root:oinstall 0750` en bestand `root:oinstall 0640`. De context bevat RUN_ID, short hostname, FQDN, SID, Oracle Home, cyclemetadata, configpad, maintenance-window-ID en creatietijd.

De OEM-wrapper blijft volledig als `oracle` draaien. Alleen deze context-filesystemhandelingen gaan met `sudo -n` naar de lokale `/usr/local/sbin/opg_context_root.sh`:

- `prepare-root`: uitsluitend de vaste contextroot voorbereiden;
- `publish`: gevalideerde context-JSON via stdin atomisch als `current_run.json` publiceren;
- `rotate <reden>`: uitsluitend een terminale context archiveren en vervangen, met historyregistratie;
- `publish-approval-stage <RUN_ID>`: uitsluitend vier vaste PLAN-artifacts uit een gevalideerde tarstream onder de vaste approvalroot publiceren;
- `publish-completion <RUN_ID>`: uitsluitend voor de actieve, lokaal coherente
  `12_COMPLETE`-run een nieuw hashgebonden `completion.json` atomisch toevoegen.

De helper accepteert geen pad of command van de wrapper. In productie zijn de contextroot (`/var/lib/oracle-patch-guard`) en runroot (`/var/log/oracle-patch-guard`) in de root-owned helper vastgelegd. De centrale sharecopy is uitsluitend installatiemedium en is nooit een toegestaan sudo-target. Onbeschikbare non-interactive sudo, afwijkende helperownership/mode, een symlink, een onveilige parentdirectory, ongeldige JSON, een niet-terminale oude run of een filesystemfout stopt fail-closed.

`OPG_ROOT` en `APPROVAL_ROOT` komen in productie uitsluitend uit de root-owned,
niet group/world-writable `/etc/oracle-patch-guard/patchGD_guard.conf`. De
root-helper parseert alleen exact `APPROVAL_ROOT` en voert de config nooit als
shellcode uit. Relatieve, lege, dubbele of lexicaal onveilige paden worden
fail-closed geweigerd. Testfixtures behouden uitsluitend onder expliciete
testmodus hun begrensde `OPG_TEST_*`/`OPG_CONTEXT_HELPER_TEST_*` overrides.

Installeer de helper en de meegeleverde sudoersregel als root:

```bash
install -o root -g root -m 0755 \
  current/oem-tasks/opg_context_root.sh \
  /usr/local/sbin/opg_context_root.sh

install -o root -g root -m 0440 \
  config/examples/oracle-patch-guard-context.sudoers \
  /etc/sudoers.d/oracle-patch-guard-context

visudo -cf /etc/sudoers.d/oracle-patch-guard-context
sudo -u oracle sudo -n \
  /usr/local/sbin/opg_context_root.sh prepare-root
```

De helper moet `root:root 0755` blijven en mag via mode of ACL niet schrijfbaar zijn voor `oracle` of `oinstall`. Ook `/usr/local/sbin`, `/usr/local`, `/usr` en `/` moeten root-owned, niet-symlink en niet group/world-writable zijn. Controleer dit vóór ingebruikname bijvoorbeeld met `namei -l /usr/local/sbin/opg_context_root.sh`. Geef `oracle` geen algemene sudo voor shell, filesystemtools, de centrale helpercopy of de gehele wrapper.

Bereid ook de vaste approvalroot eenmalig als root voor; `oracle` hoeft en mag daar niet schrijven:

```bash
install -d -o root -g oinstall -m 0750 \
  /mnt/patch-share/oracle-patch-guard/approvals
```

Bij `stage` valideert `opg_stage_approval.sh` de bestaande vier PLAN-artifacts eerst onprivileged en byte-voor-byte. Daarna streamt het uitsluitend `patch_manifest.json`, `assessment.json`, `findings.psv` en `execution_state.json` naar de lokale helper. De helper accepteert geen bron- of doelpad, weigert symlinks, onbekende of dubbele tar-items en onveilige RUN_ID's, zet directory `root:oinstall 0750` en bestanden `root:oinstall 0440`, en publiceert binnen dezelfde approvalroot atomisch. Een bestaande definitieve RUN_ID-directory wordt nooit overschreven.

Na een succesvolle core-APPLY roept de wrapper dezelfde lokale helper aan voor
completion-publicatie. De oorspronkelijke vier PLAN-artifacts en alle signer-
artifacts worden nooit overschreven. `completion.json` wordt `root:oinstall
0440`, bevat SHA256 van exact `patch_manifest.json` en `approval.json`, en wordt
alleen gepubliceerd wanneer context, lokale state, host, home, cycle,
conditionals en expiryrelatie coherent zijn. Een identieke retry is idempotent;
een afwijkend bestaand artifact wordt fail-closed geweigerd.

Vervolgfases herhalen cycle- en targetdiscovery en eisen een exacte match met deze context. Ze maken geen nieuwe RUN_ID.

`new-run` is de standaard eerste formele OEM-stap van iedere patchcycle. Een
exact passende bestaande target/cycle-context wordt ongewijzigd hergebruikt.
Een conflicterende niet-terminale context wordt fail-closed geblokkeerd. Een
terminale context van een andere cycle wordt veilig gearchiveerd en vervangen.

Een reden mag expliciet worden meegegeven:

```bash
OPG_NEW_RUN_REASON='Nieuwe OCT2026 wave na afgeronde JUL2026 run' \
  /bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh new-run
```

Zonder `OPG_NEW_RUN_REASON` maakt OPG zelf een auditreden, bijvoorbeeld:

```text
Automatic OEM run rotation: APR2026 -> JUL2026
```

Als nog geen context bestaat, wordt de reden:

```text
Initial OEM run context for JUL2026
```

Rotatie is alleen toegestaan vanuit `12_COMPLETE`, `BLOCKED`, `UNKNOWN` of
`MANUAL_INTERVENTION_REQUIRED`. De oude context wordt onder `archive/` bewaard
en de reden wordt aan `context_history.log` toegevoegd. Een PARTIAL/in-progress
run wordt niet vervangen en `current_run.json` wordt nooit blind verwijderd.
Tussen `prepare` en de eerste formele core-state kan een geldige context bewust
kort zonder run-directory bestaan. Daarom ruimt OPG een ontbrekende of corrupte
run-directory nooit automatisch op; cross-cycle gebruik blijft fail-closed.

Voor exact dezelfde actieve cycle geldt één aanvullende grens. Een context met
state `NONE` of een niet-terminale state behoudt het bestaande hergebruik;
vervolgstappen blijven zelf hun exacte state eisen. Een `12_COMPLETE`-context
wordt bij een expliciete nieuwe PLAN-lifecycle eerst via de bestaande
cryptografische completionvalidator gecontroleerd, daarna gearchiveerd en
atomisch vervangen door een unieke context die effectief op `NONE` begint. De
oude run-state en history blijven intact. `create-window` blijft uitsluitend
`NONE` accepteren en accepteert nooit de oude COMPLETE-state.

## OEM-tasks

Voor een volledig nieuwe cycle is de lifecycle-neutrale readinessvolgorde:

```bash
# Eenmalig op een fresh host via de daarvoor ingerichte privileged OEM-taak:
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_bootstrap_host.sh

/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh stage-media
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh precheck
```

PRECHECK is functioneel een vroege veiligheidscontrole, maar bij
`LOCAL_MEDIA_MODE=required` moeten eerst gevalideerde staged media aanwezig
zijn. PRECHECK vóór `stage-media` mag fail-closed blokkeren met
`MEDIA_STAGE_UNAVAILABLE`.

Een herhaalbare readinesscontrole kan daarna opnieuw los van de formele
lifecycle worden gestart:

```bash
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh precheck
```

Richt hiervoor in OEM de keten `00_BOOTSTRAP`, `OPG_STAGE_MEDIA`,
`OPG_PRECHECK` in, zonder `OPG_PREPARE_HOST`. PRECHECK gebruikt dezelfde
assessmentregels als PLAN, maar maakt geen `current_run.json`, formeel manifest
of approval-artifacts en kan APPLY niet autoriseren. Een last-minute PRECHECK
vóór APPLY is toegestaan, maar vervangt de verplichte pre-apply-hercontrole in
APPLY niet.

Een context van een andere cycle wordt voor `stage-media` en PRECHECK alleen
toegestaan wanneer de bestaande state, manifesten, approval, signatures en
completion samen exact `12_COMPLETE/COMPLETE/0` bewijzen. De historische
`current_run.json` blijft daarbij byte-identiek. Incomplete, ontbrekende of
corrupte evidence blijft `BLOCKED`.

Na de eerste PRECHECK volgt de formele lifecycle. Gebruik op iedere geselecteerde
host exact dezelfde commands:

```bash
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh new-run
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh prepare
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh create-window
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh assess
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh plan
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh stage
```

Na signing:

```bash
# Controleer de gepubliceerde approval afzonderlijk
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh approval-check

# Optioneel: read-only last-minute readinesscheck
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh precheck

/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh apply
```

In de normale happy path voert een succesvolle `apply` automatisch
completion-publicatie en daarna lokale stage-cleanup uit. De losse actie
`publish-completion` is alleen bedoeld voor recovery/republication wanneer
de patch al `12_COMPLETE` is maar de publicatie niet slaagde.

Wanneer Oracle-patching al succesvol `12_COMPLETE` bereikte maar de share-
publicatie faalde, blijft de patchstate intact en retourneert de wrapper
`OPG_COMPLETION_PUBLISH|...|status=FAILED` plus exit 30. Herstel uitsluitend de
publicatieoorzaak en herhaal daarna zonder APPLY opnieuw uit te voeren:

```bash
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh publish-completion
```

Na succesvolle completion-publicatie start de wrapper automatisch de
begrensde lokale stage-cleanup. Een cleanup-fout draait `COMPLETE` niet terug,
maar wordt zichtbaar als `cleanup=FAILED_RETAINED`. De DBA kan dezelfde
gedeelde cleanup-engine idempotent opnieuw aanroepen:

```bash
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh cleanup-stage --run-id <RUN_ID>
```

Zie [Lokale stage-cleanup](STAGE_CLEANUP.md) voor de statussen, behouden
evidence en exacte verwijdergrens.

Optionele diagnose, niet automatisch onderdeel van APPLY:

```bash
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh approval-check
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh show-context
/bin/bash /mnt/patch-share/oracle-patch-guard/current/oem-tasks/opg_oem.sh version
```

`version` leest geen configuratie of Oracle-state en toont
`OPG_VERSION|release=<release-directory>|wrapper_sha256=<sha256>`. De release
wordt afgeleid van het volledig opgeloste scriptpad, zodat een aanroep via
`current` de werkelijk gebruikte immutable release benoemt. Er is geen runtime
afhankelijkheid van `.git`.

`plan` bewaart de core-exitcode en gebruikt de bestaande result-summary wanneer die aanwezig is. `apply` leidt manifest en token af als `approvals/<RUN_ID>/patch_manifest.json` en `approval.json`; de bestaande apply/core blijft fail-closed verantwoordelijk voor leesbaarheid, signatures, binding en preapply. Completion-publicatie gebeurt pas na core-exit 0 en veroorzaakt nooit automatische patchrollback.

Zonder een geldige PLAN-context voor de actieve cycle blokkeert APPLY met
exitcode 20 en deze actiegerichte output:

```text
OPG OEM BLOCKED: APPLY vereist eerst een geldige PLAN-run voor de actieve patchcycle.
OPG_OEM_RESULT|status=BLOCKED|phase=CONTEXT|reason=PLAN_CONTEXT_MISSING|exit_code=20
```

Een aanwezige context met een echte target-, cycle- of
configuratiemetadata-afwijking krijgt
`reason=CONTEXT_METADATA_MISMATCH`; corrupte of onleesbare context blijft via
het afzonderlijke fail-closed pad geblokkeerd. APPLY start nooit automatisch
PLAN.

## Meerdere targets en signing

OEM mag voor een eerste wave rechtstreeks drie geselecteerde hosts gebruiken; een permanente OEM-group is niet vereist. Iedere host maakt zijn eigen RUN_ID en stagingdirectory. PLAN kan operationeel bijvoorbeeld 3–5 hosts parallel draaien; APPLY begint behoudend met 1–2 hosts parallel. De Home-lock blijft per target bepalen dat nooit twee runs dezelfde Oracle Home muteren.

De signing-server blijft gescheiden. Voeg aan de OEM Multi-Task PLAN-job na de
targetgebonden stagingtaken één OS Command-task toe met de secure/OEM-server als
enig target. Gebruik exact:

```bash
/secure/oracle-patch-guard/bin/opg_approve_pending.sh --all --yes
```

Deze laatste task draait alleen door de bewuste PLAN-submit. `--yes` omzeilt
uitsluitend de interactieve bevestiging; de bestaande selectie, per-run
hercontrole, single-run signer en cryptografische post-verificatie blijven
actief. De task verwerkt geldige READY-runs onafhankelijk en toont de compacte
`OPG_APPROVAL_RESULT`-eindregel naast de bestaande menselijk leesbare output.
Approval ondertekent de centrale artifacts, maar verandert de lokale
`execution_state.json` niet van `03_PLAN_GENERATED`. APPLY consumeert en
verifieert de signed approval later en voert daarna pas de bestaande
pre-apply-hercontrole uit.

## Migratie en rollback

1. Plaats en valideer centrale `active_cycle` en `opg_cycle.conf`.
2. Voer op een fresh host de gecontroleerde `opg_bootstrap_host.sh` uit.
3. Start de OEM-keten met `new-run`, gevolgd door `prepare`, `stage-media`, `create-window`, `assess`, `plan` en `stage`; test ook `show-context` op één non-productietarget.
4. Vergelijk RUN_ID, argumenten en core-resultaten met de lange commandroute.
5. Activeer daarna dezelfde korte commands voor de geselecteerde wave.

Rollback is alleen orchestrationrollback: laat `opg_oem.sh` buiten gebruik en zet de bestaande lange OEM-commands terug. Verwijder of wijzig geen Patch Guard run-state. Bewaar `current_run.json` als auditbewijs; archiveer hem alleen via `new-run`, met een expliciete of automatisch gegenereerde reden. De core, approvals en manifests hoeven voor wrapperrollback niet te worden aangepast.
