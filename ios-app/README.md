# OpenBCM-App für iPhone und iPad

Eine eigenständige App zum Lesen von OpenBCM-Mailboxen über deren
Web-Schnittstelle. Sie funktioniert mit unveränderten Mailboxen: Die App
führt die normalen Mailbox-Befehle (`CHECK`, `DIR`, `READ`) über `/cmd`
aus und wertet deren Textausgabe aus. Mailboxen mit diesem Fork liefern
auf die Kopfzeile `X-BCM-Client` hin immer die reine Textansicht.

Autor: Stephan Eichmeier, DL4STE. Lizenz: Apache 2.0 (siehe `LICENSE`).
Die App enthält keinen Code der Mailbox; für den Mailbox-Code im
übergeordneten Ordner gilt dessen eigene Lizenz (GNU GPL).

## Aufbau

- `Package.swift`, `Sources/OpenBCMKit/` – Anbindung und Auswertung, ohne
  Oberfläche, auch unter Linux testbar (`swift test`).
- `Sources/OpenBCMKit/AX25/`, `Sources/OpenBCMKit/Terminal/` – der zweite
  Weg zur Mailbox: eine AX.25-Verbindung über UDP (AXUDP) wie mit einem
  Packet-Radio-Terminal. Die App tippt dieselben Befehle am Prompt der
  Mailbox, liest Binärteile per AutoBIN und hält die Verbindung zwei
  Minuten offen (im Hintergrund wird sie getrennt). AX.25 und AutoBIN
  stammen aus dem Projekt ios-aprs (siehe `NOTICE`).
- `Tests/OpenBCMKitTests/Fixtures/` – echte Antworten einer unveränderten
  OpenBCM 1.13 (deutsch und englisch) und von DB0FFL; `term-*` sind
  Mitschnitte des Terminals derselben Mailbox.
- `App/` – die SwiftUI-App (iOS 17, iPhone und iPad).

## Bauen

Das Xcode-Projekt wird mit [XcodeGen](https://github.com/yonaskolb/XcodeGen)
aus `App/project.yml` erzeugt und nicht eingecheckt:

```sh
brew install xcodegen
cd ios-app/App && xcodegen generate
open OpenBCM.xcodeproj
```

Für ein Gerät `App/Config/Local.xcconfig` mit der Zeile
`DEVELOPMENT_TEAM = <Team-ID>` anlegen (nicht eingecheckt).

## Tests gegen eine echte Mailbox

```sh
OPENBCM_TEST_HOST=host:8080:RUFZEICHEN:passwort swift test
```

Ohne die Variable laufen nur die Tests mit den gespeicherten Antworten.

Der Terminal-Test (`LiveTerminalTests`) läuft gegen eine Mailbox mit
Telnet auf `127.0.0.1:4719` (Login `DB1ABC` ohne Passwort) und wird
übersprungen, wenn dort nichts lauscht.
