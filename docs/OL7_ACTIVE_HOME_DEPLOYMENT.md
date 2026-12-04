# Oracle Linux 7.9 met UEK6

OPG accepteert Oracle Linux 7.9 op `x86_64` met UEK6 uit de `5.4.17`-reeks vanaf
`5.4.17-2011.4.4.el7uek.x86_64`. Dezelfde platformregel geldt in PRECHECK, ASSESS,
PREAPPLY, OEM Retry en uitvoerende RESUME-routes. RHCK, ontbrekend kernelbewijs,
andere OL7-versies en andere architecturen worden geblokkeerd. Historische
afgeronde runs blijven raadpleegbaar.

Oracle certificeert Database 19c met deze UEK6-reeks vanaf RU 19.9. Verifieer
de voorwaarden voor de concrete Database RU, OJVM RU, OPatch en hostpakketten
in My Oracle Support en de patch-README's. [Oracle-certificatie voor Database 19c](https://docs.oracle.com/en/database/oracle/oracle-database/19/rnrdm/linux-certification-info.html)

## Acceptatie op een geïsoleerde OL7-host

1. Leg `cat /etc/os-release`, `uname -rm`, `bash --version`,
   `/usr/bin/python3 -I --version` en `sync --help` vast. Gebruik Python 3.6.8 of
   nieuwer op het vaste pad. Controleer op het werkelijke runbestandssysteem dat
   het schrijven en flushen van bestanden en mappen slaagt. OPG gebruikt
   padgerichte `sync` wanneer die beschikbaar is en anders Python `fsync`.
   Een fout van padgerichte `sync` blijft een fout.
2. Gebruik de bestaande BOOTSTRAP- en STAGE_MEDIA-procedure in een afzonderlijke
   acceptatieroot. Controleer de gesigneerde media, manifestvalidatie en
   `OJVM_PERL_FILE_COPY` vanuit de OEM-runtime. Controleer in PRECHECK en ASSESS
   `host_info.txt`, inclusief de herkende kernel en architectuur. Verifieer
   PREAPPLY met een geldig goedgekeurd manifest en een dry-run.
3. Controleer met een fixturehome dat een zichtbare client en beperkt
   proceszicht elk een waarschuwing geven. Controleer dat een negatieve of
   onduidelijke OPatch-uitkomst en een onbevestigde shutdown blokkeren.
4. Gebruik gesimuleerde patchacties om te bevestigen dat een afgekeurd platform
   vóór shutdown of een verdere binaire actie stopt. Controleer dat OEM Retry
   en RESUME hun checkpoint behouden en pas op een ondersteunde kernel verder
   kunnen na de bestaande approval-, media- en readiness-controles.
