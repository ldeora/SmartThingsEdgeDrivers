# Aqara P100 — Kurzleitfaden für den nächsten Alpha-Test

Bitte zunächst **nicht löschen, zurücksetzen oder neu koppeln**, falls der Sensor bereits in Zigbee verbunden ist. Den neuen Treiber im bisherigen privaten Kanal installieren; das Gerät und die bisherigen Diagnosewerte bleiben erhalten. Bitte Hub-Modell, Hub-Firmware, Sensor-Firmware und Treiberversion notieren; falls zwei Hubs vorhanden sind, auch das Modell des zweiten Hubs.

## 1. Ausgangszustand dokumentieren

- In den Einstellungen **Verbose diagnostics** einschalten (falls bereits an: aus und wieder an). Gespeicherte Diagnosewerte erscheinen als historische Momentaufnahme, nicht als neue Funkmeldungen. Screenshots von Diagnostics und Configuration sowie die betreffenden Einträge im Verlauf senden.
- **Experimental Time response** auf **Observe only**, **Experimental request wake** aus, **Commissioning reporting policy** auf **Native reports (no AD-05)** belassen. Hardware-Einstellungen zunächst unverändert lassen. Keine Reset-Experimente.
- Den tatsächlichen Modus unter **Confirm existing operating mode (local only)** bestätigen, soweit bekannt. Das ändert keine Sensor-Einstellung.
- Wenn der Sensor noch nicht gekoppelt ist: direkt neben dem Hub neu koppeln, zunächst mit nativen Reports. Keine zusätzliche Neukopplung nur wegen eines Treiberupdates.

## 2. Funktion prüfen

Bei Tür/Fenster den Sensor korrekt senkrecht und möglichst nahe am Griff, entfernt von Schloss/Magneten montieren. Tür geschlossen halten, dreimal die Taste drücken und die Kalibrieranzeige beobachten (neun schnelle blaue Blinksignale, danach etwa zwei Sekunden Dauerlicht). Dreimal normal öffnen und schließen; bei sehr sanftem Öffnen versuchsweise zuerst an die Tür klopfen. Uhrzeiten, tatsächliche Bewegungen und empfangene Ereignisse notieren. Im Object-Modus nur passende physische Aktionen testen. Keine Einstellungen auf Verdacht ändern.

## 3. Kommunikation prüfen (nur nach Rücksprache)

Unter **Connectivity probe selection** zunächst **Read application version** wählen. Dann unter Configuration **Diagnostic connectivity test** antippen und binnen 2–3 Sekunden die Sensortaste einmal drücken. Die Auswahl allein sendet nichts. Falls die Oberfläche noch die alte Beschriftung des Diagnosebefehls zeigt, vor Ausführung Rücksprache halten. Ergebnis und Uhrzeit notieren. Ein Antwortfehler ist ebenfalls ein Hinweis auf Kommunikation; Timeout bedeutet nicht automatisch offline.

Nach mindestens 130 Sekunden kann derselbe Ablauf mit **Identify (5 seconds)** erfolgen. Beobachten, ob der Sensor physisch reagiert. **Read device mode (0116)** ist ein weiterer optionaler Test; dieser Wert kann nicht lesbar sein. Nicht mehrere Befehle gleichzeitig auslösen.

## 4. Weitere Experimente einzeln und betreut

- Wenn eine Time-Anfrage im Verlauf erscheint, erst Rücksprache halten. Nur bei bestätigtem Standort mit mitteleuropäischer Zeitregel **Central Europe (EU DST rule)** auswählen. Danach erneut beobachten; der Treiber antwortet nur auf geeignete eingehende Time-Anfragen. Anschließend wieder **Observe only** einstellen. Keine anderen Experimente gleichzeitig.
- **Experimental request wake** nur bei einem gezielt vereinbarten Schreibtest (H35) aktivieren, Time-Antworten dabei aus lassen. Keine beliebigen Einstellungen anwenden.
- H34 nur für ein Ziel mit fehlenden oder unzuverlässigen Meldungen starten, auch wenn früher einmal ein Report kam. Befehl antippen, binnen 2–3 Sekunden die Sensortaste drücken, Ergebnis notieren. Vor Wiederholung mindestens 130 Sekunden warten.
- Zweites Pairing mit erhaltener Gerätekarte, Vergleich mit AD-05 oder zweitem Hub nur nach Vereinbarung. AD-05 muss vor dem entsprechenden Provisionierungsaufruf ausgewählt sein. Ein Wechsel der Auswahl nimmt alte Bindings nicht zurück. Ein Werksreset oder Protokollwechsel löscht Sensor-Einstellungen.

## 5. Beobachtung

Bei wieder zuverlässigen Reports Gerät mindestens 24 Stunden, möglichst 48 Stunden, ohne weiteren Eingriff beobachten. Batterie kann verzögert erscheinen. Bitte auch bei ausbleibenden Reports die Diagnose- und Verlaufseinträge mit Uhrzeiten senden. Logcat nur privat teilen (Netzwerkadressen und Nutzdaten können enthalten sein). Keine automatische Reset-Verhinderung, kein FCC0/00FC und keine Fernkalibrierung.

Weitere technische Details: [FIELD_INVESTIGATION.md](FIELD_INVESTIGATION.md).
