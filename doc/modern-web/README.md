# Moderne Weboberfläche für OpenBCM

**Live ausprobieren:** Die Oberfläche läuft auf der Mailbox DB0FFL unter
<https://db0ffl.de/> und kann dort als Gast ohne Anmeldung getestet werden.

*(English version below)*

Die eingebaute HTTP-Oberfläche der Mailbox (Port `http_port`, Vorgabe 8080)
hat eine zusätzliche, moderne Ansicht bekommen. Die bisherigen Ansichten
bleiben unverändert erhalten und sind jederzeit wählbar.

| Wert `a ht` | Wert `defhttpsurface` | Ansicht |
|---|---|---|
| 0 | – | Vorgabe des Sysops verwenden |
| 1 | 0 | klassisch mit Frames |
| 2 | 1 | klassisch ohne Frames, mit CSS |
| 3 | 2 | klassisch, schlicht |
| **4** | **3** | **modern, schlicht** |
| **5** | **4** | **Aurora (Verläufe, Symbole, Tab-Leiste am Handy)** |
| **6** | **5** | **Klar (hell, freundlich, wenige Hauptpunkte, Listen als Zeilen)** |

## Eigenschaften

* HTML5, passt sich an Smartphone, Tablet und PC an (Menü zum Aufklappen
  auf kleinen Bildschirmen)
* heller und dunkler Modus automatisch nach Geräteeinstellung
* kein JavaScript, keine externen Schriften oder Inhalte von Drittanbietern
* Befehlszeile mit Schnellzugriffen, übersichtliches Senden-Formular
* Schalter „Zeilen umbrechen“ für lange Ausgaben
* deutsch oder englisch, je nach Sprache des Benutzers (`a sp`)
* eigene Anmeldeseite (Rufzeichen + Passwort) statt des Passwortfensters
  des Browsers, dadurch funktioniert „Abmelden“ zuverlässig
* Impressum und Datenschutz sind auf jeder Seite verlinkt, auch auf der
  Anmeldeseite und ohne Anmeldung abrufbar
* Benutzer wechseln selbst über das Menü („Klassische Ansicht“) bzw. in den
  alten Ansichten über „modern view“

## Einstellungen

In `init.bcm`:

```
defhttpsurface 3   ; Standard für alle, die nichts gewählt haben
httpcookie 1       ; 1 = Anmelde-Cookie setzen, 0 = gar keine Cookies
httpimprint        ; Adresse des Impressums (leer = automatisch)
httpprivacy        ; Adresse der Datenschutzerklaerung (leer = automatisch)
```

Impressum und Datenschutz: Ist `httpimprint`/`httpprivacy` leer, übernimmt
die Box die Links aus dem bisherigen Menü `http/webmenu.dl`/`.gb`, deren Text
„Impressum“ bzw. „Datenschutz“ enthält. Gibt es dort keine, legt sie
Vorlagen `http/imprint.html` und `http/privacy.html` an, die der Sysop
ausfüllen muss. Diese beiden Dateien sind ohne Anmeldung abrufbar.

Anmeldung: Bei `defhttpsurface 3` und `httpcookie 1` erscheint eine eigene
Anmeldeseite. Nach dem Abmelden merkt sich ein Sitzungs-Cookie (Wert `-`)
den abgemeldeten Zustand, damit eine im Browser gespeicherte alte Anmeldung
nicht wieder greift. Mit `httpcookie 0` bleibt es beim Passwortfenster des
Browsers; Abmelden geht dann nur durch Schließen des Browsers.

Dateien im Verzeichnis `http/` (alle optional):

| Datei | Zweck |
|---|---|
| `modern.css` | Farben und Aussehen. Wird beim ersten Aufruf erzeugt und danach nie überschrieben. Oben stehen die Farbvariablen (`--accent` usw.). Löschen stellt die Vorgabe wieder her. |
| `modernmenu.txt` | eigene Menüpunkte, eine Zeile `Bezeichnung\|Adresse`, `== Titel` beginnt eine Gruppe. Beispiel in `beispiel-http/`. |
| `modernhome.html` | eigener Text auf der Startseite |
| `imprint.html`, `privacy.html` | Impressum und Datenschutzerklärung (Vorlagen werden erzeugt, falls nichts anderes eingestellt ist) |
| `webmenu.dl`, `webmenu.gb` | Menü der klassischen Ansicht; die Links daraus erscheinen auch in der modernen Ansicht unter „Weitere“ |
| `logo.gif`, `favicon.png` | Logo in der Kopfleiste bzw. Symbol für Browser und Home-Bildschirm |

## PC und Mobilgeräte getrennt

Mit `httppcsurface <Nr>` in `init.bcm` (Nummern wie bei `a ht`, also 1 bis 6;
0 = aus) bekommen Windows- und Linux-PCs eine eigene Ansicht, zum Beispiel
die klassische. Smartphones, Tablets und Macs sehen weiter die Vorgabe aus
`defhttpsurface`. Erkannt wird das am Browser (User-Agent), ohne JavaScript.
Jeder angemeldete Benutzer kann die Ansicht in jeder Oberfläche ganz unten
unter "Ansicht:" umstellen. Das wirkt sofort und wird am Benutzerkonto
gespeichert (kein Cookie). Ist `httppcsurface` gesetzt, merkt sich die Box
zwei Werte je Benutzer: einen für Windows-/Linux-PCs und einen für
Smartphone, Tablet und Mac. Gäste teilen sich ein Konto; ihre Wahl gilt
deshalb nur für die laufende Sitzung und steht in einem Sitzungs-Cookie
`bcmview` (nur die Nummer der Ansicht, verschwindet beim Schließen des
Browsers, nur bei `httpcookie 1`). In der klassischen Ansicht steht die
Auswahl oben links in der Leiste. `a ht <Nr>` setzt weiterhin den Wert für Mobilgeräte bzw.
für alle Geräte, wenn `httppcsurface` aus ist.

## Alle Benutzer auf die Vorgabe umstellen

Ältere Versionen haben bei jedem Benutzer eine feste Ansicht gespeichert,
dadurch wirkt `defhttpsurface` bei bestehenden Benutzern nicht. Einmalig
umstellen: Datei `http/surface.reset` anlegen (Inhalt egal) und als Sysop
`reorg l` ausführen (oder die nächtliche Reorganisation abwarten). Danach
stehen alle Benutzer auf 0 (= Vorgabe des Sysops), die Datei wird gelöscht.
Wer später selbst `a ht <Nr>` wählt, behält seine Wahl.

## Cookies und Datenschutz

Die Mailbox setzt höchstens ein Cookie: das Anmelde-Cookie (Name = Boxname),
damit man angemeldet bleibt. Das ist technisch notwendig; nach § 25 Abs. 2
TDDDG (früher TTDSG) ist dafür keine Einwilligung nötig, daher gibt es kein
Einwilligungs-Banner. Die Fußzeile der modernen Ansicht enthält unter
„Datenschutz & Cookies“ einen Hinweis darauf. Es gibt keine Tracking-,
Statistik- oder Werbe-Cookies und keine Inhalte von Drittanbietern.

Wer gar keine Cookies möchte, setzt `httpcookie 0`. Die Anmeldung läuft dann
nur über die Browser-Anmeldung (HTTP Basic) und gilt bis zum Schließen des
Browsers.

Hinweis: Das Anmelde-Cookie enthält Rufzeichen und Passwort (Base64, nicht
verschlüsselt). Wird die Box über das Internet erreichbar gemacht, sollte sie
hinter einem HTTPS-Proxy (z. B. nginx, HAProxy) betrieben werden.

## Bauen

Wie bisher mit `make`. Nach einem Update unbedingt vorher `make clean`
bzw. das Verzeichnis `out-*/` löschen: Das Makefile kennt die Abhängigkeiten
von den Header-Dateien nicht, und alte Objektdateien führen sonst zu
Abstürzen beim Start.

## Screenshots

Klar (`a ht 6` / `defhttpsurface 5`): Oben stehen nur Start, Eingang, Neues,
Rubriken und Mehr. Alles Weitere samt Befehlszeile liegt unter "Mehr".
Nachrichtenlisten erscheinen als Zeilen mit Titel, Absender und Datum, beim
Lesen stehen Titel und Absender oben, die technischen Kopfzeilen sind
eingeklappt. Heller Hintergrund, im Dunkelmodus des Geräts dunkel.
Farben in `http/klar.css`.

| Smartphone | Liste | PC |
|---|---|---|
| ![](screenshots/k2-handy-start.png) | ![](screenshots/k3-handy-neues.png) | ![](screenshots/k10-pc-start.png) |

Aurora:

| Smartphone | Anmeldung | PC |
|---|---|---|
| ![](screenshots/a2-handy-start.png) | ![](screenshots/a1-handy-anmeldung.png) | ![](screenshots/a7-pc-start.png) |

Schlicht:

| Smartphone | Menü | Nachricht lesen | Senden |
|---|---|---|---|
| ![](screenshots/1-handy-start.png) | ![](screenshots/2-handy-menue.png) | ![](screenshots/3-handy-lesen.png) | ![](screenshots/4-handy-senden.png) |

![PC, dunkler Modus](screenshots/6-desktop-dunkel.png)

---

# Modern web surface for OpenBCM (English)

The built-in HTTP interface got an additional modern, responsive surface.
The classic surfaces stay unchanged and can still be selected.

* Users: `a ht 5` (Aurora), `a ht 4` (modern, simple) or `a ht 1/2/3` (classic).
* Aurora colours: `http/aurora.css`; `defhttpsurface 4` makes Aurora the default.
* Every logged-in user can switch the surface at the bottom of each page ("View:"); it takes effect at once and is stored in the user record (no cookie), separately for PCs and for phones/tablets/Macs when `httppcsurface` is set.
* `httppcsurface <n>` (1..6, 0 = off): separate surface for Windows/Linux PCs; phones, tablets and Macs keep the default.
* "Klar" (`a ht 6`, `defhttpsurface 5`): bright and tidy, few main entries, message lists as rows; colours in `http/klar.css`.
* Sysop: `defhttpsurface 3` in `init.bcm` makes it the default
  (new installations use it automatically).
* `httpcookie 0` disables the login cookie completely.
* Own login page, so logging out works reliably.
* Imprint and privacy links on every page (also before login):
  `httpimprint` / `httpprivacy` in `init.bcm`, otherwise links from
  `http/webmenu.*`, otherwise generated templates `http/imprint.html`,
  `http/privacy.html`.
* Customise via `http/modern.css`, `http/modernmenu.txt`,
  `http/modernhome.html`, `http/privacy.html`, `http/logo.gif`,
  `http/favicon.png`.
* Only one strictly necessary login cookie, no tracking, no third-party
  content, no JavaScript.
* After updating, run `make clean` before `make` (the makefile does not
  track header dependencies).

Modern surface: DL4STE, 2026. Licence as OpenBCM (GPL v2).

## Ansicht für eine einzelne Anfrage

Programme, die die Textausgabe der Box auswerten, können an jede Anfrage
`bcmview=N` anhängen (N wie bei `a ht`, 1 bis 6), zum Beispiel
`/cmd?cmd=d+n&bcmview=3` für die reine Textansicht. Das gilt nur für diese
eine Anfrage; am Benutzer wird nichts gespeichert und es wird kein Cookie
gesetzt.

Dasselbe bewirkt die Kopfzeile `X-BCM-Client: <Programmname>` in der Anfrage:
Die Box antwortet dann in der reinen Textansicht (wie `bcmview=3`), Listen und
Nachrichten kommen als Text im `<pre>`-Block wie bei einer unveränderten
OpenBCM.

### Sysop-Anmeldung per HTTP

Eine unveränderte OpenBCM lehnt `SYSOP`, `MD2` und `MD5` über HTTP ab
(„Command not available via HTTP.“), weil jede Webanfrage eine eigene
Anmeldung ist. Diese Fassung erlaubt die Anmeldung in zwei Schritten:

1. `/cmd?cmd=MD5` (oder `MD2`, `SYSOP`) liefert die Abfrage wie am Terminal,
   z. B. `DB0XXX> [1234567890]`. Die Box merkt sich die erwartete Antwort für
   das angemeldete Rufzeichen, zwei Minuten lang und nur für einen Versuch.
2. Die nächste Anfrage bringt die Antwort in der Kopfzeile
   `X-BCM-Sysop: <antwort>` mit und läuft dann mit Sysop-Rechten, z. B.
   `/cmd?cmd=PS`. Bei falscher Antwort kommt „Sysop: wrong password.“
   (bzw. „Passwort falsch.“) und der Befehl wird nicht ausgeführt.

Die Passwörter stehen wie bisher in `passwd.bcm` (Zeile 1 SYSOP, 2 MD2,
3 MD5); Erfolg und Fehlschlag stehen in `pwlog.bcm`. Gäste können sich so
nicht anmelden.

Für unveränderte Boxen gibt es nur den Weg über `asysop.bcm`: Eine Zeile
`RUFZEICHEN HTTP none` gibt diesem Rufzeichen bei jeder Webanfrage
Sysop-Rechte, geprüft nur mit seinem Web-Passwort. Dann sollte `httpttypw 1`
in `init.bcm` stehen, sonst gilt im HamNet das Namensfeld als Web-Passwort.
