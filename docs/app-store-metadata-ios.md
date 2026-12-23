# OmniTools per iPhone e iPad: testi per App Store Connect

Testi pronti da copiare e incollare in App Store Connect, in italiano (lingua principale) e in inglese. Limiti di Apple: nome e sottotitolo 30 caratteri, parole chiave 100, testo promozionale 170, descrizione 4000. Tutti i testi qui sotto stanno nei limiti.

**Regole per non farsi respingere i testi** (linea guida 2.3 di Apple):

- non scrivere «velocizza il telefono», «libera la RAM», «ottimizza la batteria» né percentuali di spazio promesse: l'app non fa queste cose;
- la parola **«WhatsApp» non va nel nome, nel sottotitolo, nelle parole chiave né negli screenshot** (è un marchio di altri); nella descrizione si usano giri di frase come «foto salvate dalle chat»;
- niente nomi di app concorrenti nelle parole chiave.

I testi dicono la stessa cosa della [informativa sulla privacy](privacy-ios.md) e delle risposte «Privacy dell'app»: se ne cambi uno, cambia anche gli altri.

---

## Italiano (lingua principale)

**Nome** (unico su tutto l'App Store; il nome semplice «OmniTools» è quasi certamente occupato)
```
OmniTools Pulizia
```
Alternativa se anche questo è preso:
```
OmniTools – Doppioni e spazio
```

**Sottotitolo**
```
Foto doppie, spazio e riordino
```

**Testo promozionale** (facoltativo, si cambia senza nuova revisione)
```
Trova le foto doppie e simili, vedi cosa occupa spazio e riordina le cartelle per anno e mese. Tutto sul telefono, niente eliminato senza la tua conferma.
```

**Descrizione**
```
OmniTools ti aiuta a fare ordine tra foto e file, senza sorprese.

FOTO DOPPIE E SIMILI
Trova la stessa foto salvata più volte e le foto molto simili (raffiche, copie ridimensionate o ricompresse) nel rullino e in iCloud Foto. In ogni gruppo una foto resta sempre: scegli tu cosa togliere, oppure metti le foto in un album da controllare con calma.

COSA OCCUPA SPAZIO
Mostra in un colpo d'occhio le foto e i video salvati dalle chat nel rullino, i video più grandi e gli screenshot, con lo spazio che occupano.

CARTELLE DI FILE E ICLOUD DRIVE
Scegli una cartella dall'app File: OmniTools trova i doppioni e può riordinare le foto in cartelle per anno e mese. Ogni operazione resta in un registro e l'ultima si annulla con il tasto Ripristina.

CONTATTI DOPPI
Trova le schede ripetute della rubrica e riunisce telefoni, email e indirizzi in una sola. Prima di ogni modifica salva una copia di sicurezza che puoi esportare o ripristinare (le note dei contatti non sono leggibili dalle app e non sono comprese).

WIDGET
Quanto spazio resta, direttamente sulla schermata Home.

LA REGOLA D'ORO: NIENTE SENZA LA TUA CONFERMA
OmniTools non elimina nulla da solo. Le foto eliminate restano 30 giorni in «Eliminati di recente» di Foto; i file vanno in «Eliminati di recente» dell'app File.

LA TUA PRIVACY
Tutto avviene sul dispositivo. Nessun account, nessuna pubblicità, nessun dato raccolto: l'app non invia nulla a nessuno.

Funziona su iPhone e iPad.
```

**Parole chiave** (separate da virgola, senza spazi)
```
doppioni,duplicati,foto,simili,spazio,pulizia,screenshot,video,riordino,icloud,contatti,widget
```

**Categoria**: Utility (principale), Foto e video (secondaria, facoltativa).

**Copyright**: `2026 [NOME TITOLARE]`

---

## English

**Name** (the name is unique across the whole App Store: keep the Italian one)
```
OmniTools Pulizia
```

**Subtitle**
```
Find duplicates, free space
```

**Promotional text**
```
Find duplicate and similar photos, see what takes up space and sort folders by year and month. All on your device, nothing deleted without your confirmation.
```

**Description**
```
OmniTools helps you tidy up your photos and files, with no surprises.

DUPLICATE AND SIMILAR PHOTOS
Finds the same photo saved more than once and very similar photos (bursts, resized or recompressed copies) in your library and in iCloud Photos. One photo in every group is always kept: you choose what to remove, or put the photos in an album to review at your own pace.

WHAT TAKES UP SPACE
Shows at a glance the photos and videos saved from chats to your library, your largest videos and your screenshots, with the space they use.

FILES AND ICLOUD DRIVE FOLDERS
Pick a folder in the Files app: OmniTools finds duplicates and can sort photos into folders by year and month. Every operation is logged, and the latest one can be undone with the Restore button.

DUPLICATE CONTACTS
Finds repeated cards in your address book and brings phone numbers, emails and addresses together in one. Before every change it saves a backup you can export or restore (contact notes can't be read by apps and are not included).

WIDGET
How much space is left, right on your Home Screen.

THE GOLDEN RULE: NOTHING WITHOUT YOUR CONFIRMATION
OmniTools never deletes anything on its own. Deleted photos stay in Photos' "Recently Deleted" for 30 days; files go to "Recently Deleted" in the Files app.

YOUR PRIVACY
Everything happens on your device. No account, no ads, no data collected: the app sends nothing to anyone.

Works on iPhone and iPad.
```

**Keywords**
```
duplicate,photos,similar,cleaner,storage,space,screenshots,videos,tidy,icloud,contacts
```

---

## TestFlight: «Cosa testare» / "What to Test"

**Italiano**
```
- Foto: analisi di un rullino con molte foto (quanto dura, e il tasto «Interrompi»).
- Foto: selezione automatica dei doppioni esatti; il menu «Somiglianza…».
- Foto: tasto «Album» → controllare in Foto l'album «OmniTools – da controllare».
- Foto: eliminazione → la conferma di iOS e le foto in Foto › Eliminati di recente.
- Spazio: le tre categorie (foto salvate dalle chat, video grandi, screenshot).
- Contatti: completare una scheda, eliminare i doppioni, ripristinare dalla copia di sicurezza (meglio con contatti di prova).
- Widget «Spazio libero» sulla schermata Home.
- Cartelle: scegliere una cartella di iCloud Drive con doppioni; spostarli in Eliminati di recente e usare Ripristina; riordino per anno e mese e Ripristina.
- Novità: iPad in verticale e orizzontale (tutte e 4 le rotazioni) e in Split View.
```

**English**
```
- Photos: scan a library with many photos (how long it takes, and the Stop button).
- Photos: automatic selection of exact duplicates; the "Similarity…" menu.
- Photos: the "Album" button → check the "OmniTools – da controllare" album in Photos.
- Photos: deletion → the iOS confirmation, and the photos in Photos › Recently Deleted.
- Storage: the three categories (photos saved from chats, large videos, screenshots).
- Contacts: complete a card, delete the duplicates, restore from the backup (test contacts recommended).
- "Free space" widget on the Home Screen.
- Folders: pick an iCloud Drive folder with duplicates; move them to Recently Deleted and use Restore; sort by year and month and Restore.
- New: iPad in portrait and landscape (all 4 rotations) and in Split View.
```

---

## Note per il revisore Apple (campo «Notes» in App Review Information, in inglese)

```
The app works entirely on-device: no account, no network calls, no data collection. It never deletes anything without confirmation: photo deletions use the standard iOS Photos confirmation and go to Recently Deleted (30 days); file deletions go to the Files app's Recently Deleted and can be restored from within the app. The Contacts tab finds duplicate cards on-device; a vCard backup is saved in the app before any change, and duplicates are deleted only after an explicit confirmation. Contacts access is requested only when the user starts the scan. Photo library access is required for the main feature (duplicate detection on thumbnails). The Folders tab works without photo access: tap "Choose a folder" and pick any folder in Files.
```

Nessun account demo: lascia vuoti i campi «Sign-in required» / nome utente e password.

---

## URL da inserire

| Campo | Valore |
|---|---|
| URL della politica sulla privacy | [URL] (l'indirizzo dove pubblichi `docs/privacy-ios.md`) |
| URL di assistenza | [URL] (una pagina tua o la pagina del progetto con un contatto) |
| URL di marketing | facoltativo, si può lasciare vuoto |
| Email di contatto per la revisione | [EMAIL] |
