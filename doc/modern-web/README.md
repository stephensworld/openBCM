# Moderne Weboberfläche für OpenBCM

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
| **4** | **3** | **modern (neu)** |

## Eigenschaften

* HTML5, passt sich an Smartphone, Tablet und PC an (Menü zum Aufklappen
  auf kleinen Bildschirmen)
* heller und dunkler Modus automatisch nach Geräteeinstellung
* kein JavaScript, keine externen Schriften oder Inhalte von Drittanbietern
* Befehlszeile mit Schnellzugriffen, übersichtliches Senden-Formular
* Schalter „Zeilen umbrechen“ für lange Ausgaben
* deutsch oder englisch, je nach Sprache des Benutzers (`a sp`)
* Benutzer wechseln selbst über das Menü („Klassische Ansicht“) bzw. in den
  alten Ansichten über „modern view“

## Einstellungen

In `init.bcm`:

```
defhttpsurface 3   ; Standard für alle, die nichts gewählt haben
httpcookie 1       ; 1 = Anmelde-Cookie setzen, 0 = gar keine Cookies
```

Dateien im Verzeichnis `http/` (alle optional):

| Datei | Zweck |
|---|---|
| `modern.css` | Farben und Aussehen. Wird beim ersten Aufruf erzeugt und danach nie überschrieben. Oben stehen die Farbvariablen (`--accent` usw.). Löschen stellt die Vorgabe wieder her. |
| `modernmenu.txt` | eigene Menüpunkte, eine Zeile `Bezeichnung\|Adresse`, `== Titel` beginnt eine Gruppe. Beispiel in `beispiel-http/`. |
| `modernhome.html` | eigener Text auf der Startseite |
| `privacy.html` | eigene Datenschutzerklärung, wird in der Fußzeile verlinkt |
| `logo.gif`, `favicon.png` | Logo in der Kopfleiste bzw. Symbol für Browser und Home-Bildschirm |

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

| Smartphone | Menü | Nachricht lesen | Senden |
|---|---|---|---|
| ![](screenshots/1-handy-start.png) | ![](screenshots/2-handy-menue.png) | ![](screenshots/3-handy-lesen.png) | ![](screenshots/4-handy-senden.png) |

![PC, dunkler Modus](screenshots/6-desktop-dunkel.png)

---

# Modern web surface for OpenBCM (English)

The built-in HTTP interface got an additional modern, responsive surface.
The classic surfaces stay unchanged and can still be selected.

* Users: `a ht 4` (modern) or `a ht 1/2/3` (classic), or use the menu entry.
* Sysop: `defhttpsurface 3` in `init.bcm` makes it the default
  (new installations use it automatically).
* `httpcookie 0` disables the login cookie completely.
* Customise via `http/modern.css`, `http/modernmenu.txt`,
  `http/modernhome.html`, `http/privacy.html`, `http/logo.gif`,
  `http/favicon.png`.
* Only one strictly necessary login cookie, no tracking, no third-party
  content, no JavaScript.
* After updating, run `make clean` before `make` (the makefile does not
  track header dependencies).

Modern surface: DL4STE, 2026. Licence as OpenBCM (GPL v2).
