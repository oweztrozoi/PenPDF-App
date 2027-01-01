<p align="center"><img src="Icon/AppIcon.png" width="128" alt="PenPDF-Symbol"></p>

<h1 align="center">PenPDF</h1>

<p align="center">Mit dem Apple Pencil auf PDFs schreiben, die Rechnung von einer KI prüfen lassen und Fehler direkt auf dem Blatt ausbessern.</p>

<p align="center">
<a href="https://github.com/oweztrozoi/PenPDF-App/releases/latest"><b>IPA laden</b></a> ·
<a href="https://oweztrozoi.github.io/PenPDF-App/">Website</a> ·
<a href="#installation">Installation</a> ·
<a href="#funktionen">Funktionen</a> ·
<a href="#selbst-bauen">Selbst bauen</a> ·
<a href="README.md">English</a>
</p>

<p align="center"><img src="docs/bilder/korrektur.gif" width="800" alt="Korrekturmodus: Eine Karte erklärt den fehlenden Faktor, er wird auf dem Blatt ergänzt, danach stimmt alles"></p>

> [!IMPORTANT]
> **Dieses Projekt ist vollständig mit KI erstellt.** Code, Tests, App-Symbol und auch diese README stammen von Claude. Ich habe die App entworfen und auf meinem iPad ausprobiert, aber niemand mit Fachkenntnis hat den Code geprüft. Verwende sie auf eigenes Risiko und behalte Kopien von wichtigen Dokumenten.

> [!TIP]
> **Neu, als Beta: [PenPDF Live](https://github.com/oweztrozoi/PenPDF-Live-App/blob/main/README.de.md).** Eine eigene iPad-App, die Claude von deinem Computer aus steuert, über einen MCP-Server für Linux, Windows und macOS. Claude legt dir Aufgaben aufs iPad, liest deine Schrift und korrigiert sie. Probier es gern aus; manches funktioniert vielleicht noch nicht.

Für iPad mit Apple Pencil, ab iPadOS 17. Die Oberfläche gibt es auf Deutsch und Englisch, jede weitere Sprache übersetzt auf Wunsch eine KI.

## Funktionen

### Korrektur direkt auf dem Blatt

Du rechnest auf dem Übungsblatt und lässt einen Ausschnitt oder das ganze Dokument prüfen. Der Korrekturmodus führt dich von Fehler zu Fehler: Die aktuelle Aufgabe bleibt scharf, der Rest wird weichgezeichnet, eine Karte erklärt den Fehler mit gesetzten Formeln und bei Bedarf einer Skizze. Du besserst an Ort und Stelle aus und lässt noch einmal prüfen.

Die KI ist freiwillig, und du wählst den Weg:

| Weg | Was du brauchst |
|---|---|
| Über einen Chat | Nichts weiter. PenPDF kopiert Bild und Anfrage, du fügst sie in Claude, Gemini oder einen anderen Chat ein und kopierst die Antwort zurück. |
| Claude-API | Einen eigenen API-Key. Anthropic verrechnet die Anfragen direkt mit dir. |
| Apple Intelligence | Ein unterstütztes iPad ab iPadOS 26. Nur für Sortieren, Vorlagen und Sticker, nicht für die Korrektur. |

### Schreiben und zeichnen

- Stifte mit eigenen Farben, Stärken und Deckkraft, Marker, Radierer mit einstellbarer Größe
- Lineal und Geodreieck mit Millimeterteilung passend zum Blattformat
- Strich am Ende kurz halten: daraus wird eine Linie, ein Kreis, ein Rechteck, ein Dreieck oder ein Pfeil
- Kritzeln löscht, was darunter steht
- Platz mitten im Blatt schaffen, Seiten trennen, leere Seiten einfügen
- Kariert, liniert, gepunktet oder eigene Vorlagen

### Lesen

- Buch-Ansicht zum Umblättern, im Querformat als Doppelseite
- Frei zoomen und scrollen, mehrere Dokumente in Tabs
- Heller und dunkler Modus, auf Wunsch mit dunklem Blatt
- Inhaltsverzeichnis aus dem PDF oder selbst angelegt
- Leisten und Knöpfe frei anordnen

### Bibliothek und Scannen

- Ordner, Suche, Schnellfilter und die zuletzt geöffneten Dokumente
- Auf Wunsch schlägt die KI Ordner vor, verschoben wird erst nach deinem Ja
- Mehrere Seiten auf einmal scannen, Fotos als Seite oder direkt aufs Blatt
- Export mit Notizen, ohne Notizen, nur die Notizen oder als Bilder
- Papierkorb für 30 Tage, dazu die letzten zehn Stände deiner Notizen

### Sticker, Timer, Farben

- Sticker aus Bildern, ZIP-Dateien und WhatsApp-Paketen, auch animiert
- Prüfungstimer mit Hinweisen vor Schluss und Pomodoro-Timer
- App-Symbol in zehn Farben

<p align="center"><img src="docs/bilder/timer.gif" width="420" alt="Der Ring des Prüfungstimers füllt sich und wird von Grün über Gelb zu Rot"></p>

![Das App-Symbol in zehn Farben](Icon/vorschau-alle.png)

### In deiner Sprache

<p align="center"><img src="docs/bilder/sprache.gif" width="380" alt="Eine KI übersetzt die Oberfläche ins Spanische, danach ist die App spanisch"></p>

- Deutsch und Englisch sind eingebaut und lassen sich jederzeit umschalten
- Jede andere Sprache übersetzt Claude über deinen API-Key oder ein beliebiger Chat per Copy-and-paste
- Eine fertige Übersetzung lässt sich als Datei weitergeben
- Korrekturen und Feedback der KI kommen in der gewählten Sprache

Selbsttest, Diagnose und Dateinamen wie „Name (Notizen).pdf“ bleiben in jeder Sprache deutsch.

## Installation

PenPDF gibt es nicht im App Store. Die IPA ist unsigniert und wird mit [SideStore](https://sidestore.io/) und deinem eigenen Apple-Account installiert, ohne Jailbreak.

1. SideStore nach der **[offiziellen Anleitung](https://docs.sidestore.io/docs/installation/prerequisites)** einrichten (Englisch). Einen Computer brauchst du nur dafür.
2. Am iPad die IPA aus dem [neuesten Release](https://github.com/oweztrozoi/PenPDF-App/releases/latest) laden.
3. LocalDevVPN einschalten, in SideStore „My Apps“ öffnen, auf das Plus tippen und die Datei auswählen.

Mit einem kostenlosen Apple-Account musst du die App alle sieben Tage in SideStore auffrischen, und es sind höchstens drei Apps gleichzeitig erlaubt, SideStore mitgezählt.

## Daten und Google Drive

Dokumente und Notizen liegen auf deinem iPad und sind in der Dateien-App sichtbar. Im Code und in der IPA stecken keine Zugangsdaten und keine Client-ID.

Die Sicherung in Google Drive ist freiwillig und braucht einen eigenen Google-Zugang:

1. In der [Google Cloud Console](https://console.cloud.google.com/) ein Projekt anlegen und die „Google Drive API“ aktivieren.
2. Den Zustimmungsbildschirm einrichten und das eigene Google-Konto als Testnutzer eintragen.
3. Eine OAuth-Client-ID vom Typ „iOS“ mit der Bundle-ID `at.penpdf.app` erstellen.
4. Die ID in den Einstellungen von PenPDF unter Konto & Sync › „OAuth-Client-ID“ einfügen, „Übernehmen“ tippen und anmelden.

PenPDF darf deine Drive-Dateien lesen, um PDFs zu importieren. Ändern und löschen kann es nur Dateien, die es selbst angelegt hat.

## Bekannte Einschränkungen

- In der Doppelseite geht ein Strich nicht über den Falz.
- Animierte Sticker aus einer älteren Sicherung können still bleiben. Dann hilft es, das Paket neu zu importieren.
- Die App ist für das iPad gestaltet. Auf dem iPhone ist sie nicht ausprobiert.

## Selbst bauen

PenPDF wird ohne Mac mit [xtool](https://github.com/xtool-org/xtool) gebaut, entwickelt wird unter Linux mit Swift 6.4.2 und dem iOS-27.1-SDK. Ist xtool samt SDK eingerichtet:

```bash
./build.sh
```

Die fertige Datei liegt danach unter `xtool/PenPDF.ipa`. Eine eigene Client-ID kannst du in `Sources/PenPDF/Config.swift` fest eintragen.

Die Tests laufen unter Linux ohne Gerät, gegen ein nachgebautes Drive und eine nachgebaute Claude-API:

```bash
./Tests/DriveSync/run.sh
```

## Fehler melden und mitmachen

- **Issues sind willkommen.** Vielleicht behebe ich den Fehler, vielleicht auch nicht. Das ist ein privates Projekt ohne Zusagen.
- **Pull Requests übernehme ich nicht.** Mir fehlen die Kenntnisse, um fremden Code auf Sicherheit zu prüfen, deshalb baue ich grundsätzlich keinen ein.

## Lizenz

Was für dieses Projekt entstanden ist (Code, Texte, App-Symbol), steht unter der [MIT-Lizenz](LICENSE): Du darfst es benutzen, ändern und weitergeben, auch in eigenen Projekten, solange der Lizenztext dabei bleibt.

Die Lizenz gilt nur dafür. Software und Dienste von anderen, etwa Apples Frameworks, Google Drive oder die Claude-API, haben eigene Bedingungen, ebenso Namen und Marken, die anderen gehören.

PenPDF steht in keiner Verbindung zu Apple, Google, Anthropic oder SideStore.
