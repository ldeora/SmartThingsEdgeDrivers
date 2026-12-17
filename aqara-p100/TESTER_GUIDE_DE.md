# Aqara P100 – kurzer Test mit dem neuen Treiber

Bitte erst beginnen, wenn die neue Treiberversion auf deinem Hub installiert ist. Beim ersten Schritt gehen die bisherigen Sensor-Einstellungen und die alte SmartThings-Gerätekarte verloren.

0. Falls der Sensor gerade über Matter verbunden oder noch im Thread-/Matter-Modus ist: bitte zuerst melden.
1. Sensor in der SmartThings-App löschen. Die Taste am Sensor **10-mal schnell** drücken (Werkseinstellungen).
2. Sensor **direkt neben dem Hub** per Zigbee hinzufügen. Falls er nicht gefunden wird, bitte melden; nicht zu Matter wechseln.
3. In der Geräteansicht unter ⋮ → Einstellungen **Verbose protocol diagnostics** einschalten. Die übrigen Einstellungen unverändert lassen.
4. Sensor senkrecht nahe am Griff befestigen, mit Abstand zum Schloss und zu Magneten. Tür schließen, Taste **3-mal** drücken. Erfolgreiche Kalibrierung: neun schnelle Blinksignale, danach etwa zwei Sekunden Licht.
5. Tür **3-mal öffnen und schließen**, dann an die Tür klopfen und erneut öffnen. Screenshot von **Verlauf und Diagnostics** machen (auch wenn nichts passiert).
6. ⋮ → Einstellungen → **Experimental Time response** → **Central Europe (EU DST rule)** auswählen (für einen Standort mit mitteleuropäischer Zeit).
7. In SmartThings „Gerät hinzufügen“ → „In der Nähe suchen“ starten. Dann die Taste am Sensor **5 Sekunden** halten, bis die LED schnell blinkt, und loslassen. Sensor **nicht löschen**. Möglicherweise erscheint kein neues Gerät – das allein bedeutet nicht, dass die Kopplung fehlgeschlagen ist. Nach einer Minute die Suche beenden. Die bisherige Gerätekarte und die Einstellung aus Schritt 6 müssen noch da sein. Falls eine neue Gerätekarte entsteht oder die Einstellung zurückgesetzt wurde, bitte melden und hier aufhören.
8. Schritt 5 bei unveränderter Montage wiederholen. Erneut Screenshots von Verlauf und Diagnostics machen.
9. Am nächsten Tag: Ist der Sensor offline? Tür nochmals öffnen und schließen. Screenshots von Verlauf und Diagnostics schicken. Bis dahin keine weiteren Einstellungen ändern oder erneut koppeln.

Weitere Experimente sind für diesen Test nicht nötig. Bitte Screenshots und ggf. Logcat nur privat schicken. [Technische Hinweise](FIELD_INVESTIGATION.md)
