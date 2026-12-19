# Aqara P100 – kurzer Test mit dem neuen Treiber

Bitte erst beginnen, wenn die neue Treiberversion auf deinem Hub installiert ist. Falls der Sensor noch im Thread-/Matter-Modus ist, bitte zuerst melden und hier aufhören.

## Firmware des bereits gekoppelten Zigbee-Sensors prüfen

1. **Sensor nicht löschen oder zurücksetzen.** Unter ⋮ → Einstellungen **Verbose protocol diagnostics** einschalten. Alle anderen Einstellungen so lassen.
2. In SmartThings „Gerät hinzufügen“ → „In der Nähe suchen“ starten. Dann die Taste am Sensor **5 Sekunden** halten und loslassen, sobald die LED schnell blinkt. Nach einer Minute die Suche beenden. Es kann sein, dass kein neues Gerät erscheint. Falls die bisherige Karte fehlt oder eine neue erscheint, bitte melden und hier aufhören.
3. Bitte Screenshots von **Verlauf**, **Diagnostics** und der Seite **Informationen** schicken, auch wenn dort keine Firmwareversion steht. **Bitte nicht nach Updates suchen.**

Damit ist der Firmwaretest beendet.

## Früherer Vergleichstest für den noch nicht zurückgesetzten T6-Sensor

Diesen Test nur durchführen, wenn wir ihn ausdrücklich vereinbart haben. Bei Schritt 1 gehen die bisherigen Sensor-Einstellungen und die alte SmartThings-Gerätekarte verloren.

1. Sensor in der SmartThings-App löschen. Die Taste am Sensor **10-mal schnell** drücken (Werkseinstellungen).
2. Sensor **direkt neben dem Hub** per Zigbee hinzufügen. Falls er nicht gefunden wird, bitte melden und nicht zu Matter wechseln.
3. In der Geräteansicht unter ⋮ → Einstellungen **Verbose protocol diagnostics** einschalten. Die übrigen Einstellungen unverändert lassen.
4. Sensor senkrecht nahe am Griff befestigen, mit Abstand zum Schloss und zu Magneten. Tür schließen, Taste **3-mal** drücken. Erfolgreiche Kalibrierung: neun schnelle Blinksignale, danach etwa zwei Sekunden Licht.
5. Tür **3-mal öffnen und schließen**, dann an die Tür klopfen und erneut öffnen. Screenshot von **Verlauf und Diagnostics** machen (auch wenn nichts passiert).
6. ⋮ → Einstellungen → **Experimental Time response** → **Central Europe (EU DST rule)** auswählen (für einen Standort mit mitteleuropäischer Zeit).
7. In SmartThings „Gerät hinzufügen“ → „In der Nähe suchen“ starten. Dann die Taste am Sensor **5 Sekunden** halten, bis die LED schnell blinkt, und loslassen. Sensor **nicht löschen**. Möglicherweise erscheint kein neues Gerät – das allein bedeutet nicht, dass die Kopplung fehlgeschlagen ist. Nach einer Minute die Suche beenden. Die bisherige Gerätekarte und die Einstellung aus Schritt 6 müssen noch da sein. Falls die alte Karte fehlt, eine neue Karte entsteht oder die Einstellung zurückgesetzt wurde, bitte melden und hier aufhören.
8. Schritt 5 bei unveränderter Montage wiederholen. Erneut Screenshots von Verlauf und Diagnostics machen.
9. Am nächsten Tag: Ist der Sensor offline? Tür nochmals öffnen und schließen. Screenshots von Verlauf und Diagnostics schicken. Bis dahin keine weiteren Einstellungen ändern oder erneut koppeln.

Weitere Experimente sind für diesen Test nicht nötig. Bitte Screenshots und ggf. Logcat nur privat schicken. [Technische Hinweise](FIELD_INVESTIGATION.md)
