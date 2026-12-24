# OmniTools

Una cassetta degli attrezzi per macOS, in stile Norton Utilities ma su misura: pulizia, analisi dello spazio, riordino delle cartelle, duplicati, stato del sistema, elementi all'avvio e un assistente AI (Claude) che propone cosa spostare o eliminare e chiede sempre prima.

**Regola d'oro: l'app non cancella mai nulla in modo definitivo.** Ogni rimozione passa per il Cestino, dopo una tua conferma, e viene scritta nel registro.

## Installazione

Serve un Mac con macOS 14 (Sonoma) o successivo, **Xcode** (dall'App Store, aperto almeno una volta) e **XcodeGen** (`brew install xcodegen`: se manca lo script lo installa da solo con Homebrew).

```bash
cd ~/Documents
git clone -b claude/elegant-clarke-f2mj1a https://github.com/cirobarone78/Mac-utility.git
cd Mac-utility
./scripts/build-app.sh --install
```

Lo script genera il progetto Xcode (`macOS/project.yml`), compila, crea `OmniTools.app` con la sua icona, la firma, la copia in **Applicazioni** e la apre. Per aggiornarla: `git pull` e di nuovo `./scripts/build-app.sh --install`.

### File di installazione (.dmg)

Per installare OmniTools con doppio clic, anche su un altro Mac e senza Xcode:

```bash
./scripts/dmg-mac.sh
```

Crea `build/OmniTools-<versione>.dmg`: si apre, si trascina OmniTools su «Applicazioni» e si avvia. Vale per i Mac con chip Apple e Intel (macOS 14 o successivo). L'app è firmata «Developer ID» e autenticata da Apple: serve Internet, l'account sviluppatore in Xcode › Impostazioni › Account e qualche minuto di attesa. Non è una pubblicazione sull'App Store.

- Per aggiornare: chiudi OmniTools, apri il `.dmg` nuovo e sostituisci l'app. Non si aggiorna da sola.
- La firma è diversa da quella di `build-app.sh`: passando da un metodo all'altro macOS può chiedere di nuovo i permessi (Accesso completo al disco, Automazione).
- `./scripts/dmg-mac.sh --senza-apple` fa solo una prova veloce della firma: quel file su altri Mac verrebbe bloccato.

Per sviluppare: `open Package.swift` (si apre in Xcode, schema «OmniTools», poi ⌘R) e `swift test` per i test. Oppure `./scripts/mac-project.sh`, che apre il progetto dell'app vera e propria (schema «OmniToolsMac»).

### Build con Xcode e Comandi Rapidi

`./scripts/build-app.sh` compila con Xcode (`xcodebuild`) un progetto generato da XcodeGen a partire da `macOS/project.yml`. Serve perché solo la build di Xcode aggiunge all'app i dati che fanno comparire le azioni di OmniTools in **Comandi Rapidi** e in **Siri** (`Contents/Resources/Metadata.appintents`): Analizza il Mac, Salva report PDF, Controlla un link o un testo, Spazio libero sul Mac, Apri una sezione di OmniTools. Nessuna azione pulisce o cancella nulla.

- Il progetto (`macOS/OmniToolsMac.xcodeproj`) e i file intermedi (`build/`) si rigenerano a ogni build e non vanno in git.
- `Info.plist` ed entitlements stanno in un posto solo, `macOS/Info.plist` e `macOS/OmniTools.entitlements`, usati da entrambe le build (quelli del widget sono `macOS/OmniToolsWidget-Info.plist` e `macOS/OmniToolsWidget.entitlements`). La versione «per le persone» è `MARKETING_VERSION` in `macOS/project.yml`; il numero di build viene da `git describe`, come prima.
- **Firma**: lo script usa lo stesso certificato «Apple Development» di prima (o la firma ad-hoc se non c'è), quindi i permessi già dati (Accesso completo al disco, Automazione) restano. Con `OMNITOOLS_SIGN=auto ./scripts/build-app.sh` la firma la gestisce Xcode con l'account in Xcode › Impostazioni › Account. Il Team viene dal certificato; si può forzare con `OMNITOOLS_TEAM=XXXXXXXXXX`.
- Se qualcosa non va: il log completo è in `build/xcodebuild.log`, e `./scripts/build-app.sh --legacy` (con o senza `--install`) rifà la build di prima con `swift build`, identica ma senza Comandi Rapidi né widget.

Una volta sola, dopo la prima build con Xcode:

1. Controlla che lo script abbia scritto «Azioni per Comandi Rapidi e Siri incluse». Se avvisa che manca `Metadata.appintents`, cerca «appintents» in `build/xcodebuild.log`.
2. Apri l'app (`--install` lo fa già): macOS registra le azioni solo dopo il primo avvio.
3. Apri Comandi Rapidi e cerca «OmniTools» tra le app. Se le azioni non ci sono: chiudi Comandi Rapidi, riapri OmniTools, al limite riavvia il Mac.
4. Se macOS chiede di nuovo i permessi (Accesso completo al disco, Automazione), ridalli una volta: succede solo se la firma è cambiata (ad esempio senza certificato «Apple Development»).

«Analizza il Mac» e «Salva report PDF» fanno l'analisi completa e possono durare qualche minuto: da Comandi Rapidi va bene, Siri a voce può smettere di aspettare prima della fine (l'analisi finisce comunque e finisce nello storico). Se OmniTools è chiusa, macOS la apre per eseguire l'azione.

### Widget «Salute del Mac»

La build con Xcode aggiunge anche un widget per la scrivania e il Centro Notifiche (`Contents/PlugIns/OmniToolsWidget.appex`):

- **Piccolo**: l'anello con il punteggio di salute e il giudizio (Ottimo, Buono, Da sistemare, Attenzione).
- **Medio**: in più lo spazio libero (letto dal widget stesso, ogni ora) e l'ultimo backup di Time Machine.

Il widget non analizza nulla: mostra l'ultima analisi completa, cioè la Pulizia intelligente, l'analisi automatica con report e le azioni «Analizza il Mac» e «Salva report PDF» di Comandi Rapidi. Dopo ognuna si aggiorna subito. Finché non c'è nessuna analisi dice «Apri OmniTools e fai un'analisi». Toccandolo si apre OmniTools.

Per aggiungerlo: clic destro sulla scrivania › **Modifica widget**, cerca «OmniTools» e trascina «Salute del Mac» (piccolo o medio) sulla scrivania o nel Centro Notifiche.

- App e widget si passano i dati in una cartella condivisa (gruppo di app `TEAMID.group.app.omnitools`, in `~/Library/Group Containers/`), con il Team ID del certificato «Apple Development»: non serve registrare nulla sul portale sviluppatori. Lo script controlla che widget e gruppo ci siano e lo dice («Widget "Salute del Mac" incluso»), altrimenti spiega cosa manca.
- Senza certificato (firma ad-hoc) il widget c'è ma resta su «Apri OmniTools e fai un'analisi»; con `--legacy` il widget non c'è. In entrambi i casi l'app funziona come sempre.
- Se il widget non compare nella galleria: apri OmniTools una volta, poi riapri «Modifica widget»; al limite riavvia il Mac. Se macOS chiede di consentire a OmniTools l'accesso ai dati di altre app, il gruppo non coincide con il Team della firma: rifai la build con lo script.

### Assistente AI

Serve una chiave API di Anthropic (console.anthropic.com → API Keys): la si inserisce nella schermata «Assistente AI» e resta nel Portachiavi del Mac. In alternativa, la variabile `ANTHROPIC_API_KEY` impostata nello schema di Xcode. Privacy verso l'AI:
- **File di sistema e delle app**: arrivano nome, tipo, dimensione e date.
- **File personali** (Documenti, Scrivania, Download, iCloud, Google Drive…): «Chiedi all'AI cos'è» e il Medico inviano solo tipo, dimensione e cartella, mai il nome.
- **Assistente e Rinomina**: lavorano sui nomi, quindi su una cartella personale chiedono ogni volta il consenso prima di inviarli.
- **Contenuto dei file**: arriva all'AI solo con l'opzione «Leggi l'inizio di PDF e file di testo» della Rinomina, che è spenta di serie.

### Strumenti di sviluppo

Per chi sviluppa app: simulatori iOS, sistemi iOS e watchOS dei simulatori, supporto dispositivi di Xcode, emulatori e immagini di sistema Android, cache di npx e Homebrew, modelli di intelligenza artificiale (Ollama, Hugging Face) e cartelle che si ricostruiscono nei progetti (node_modules, Pods, build, .build, .gradle). Propone di tenere il simulatore iPhone e iPad usati per ultimi, l'ultima versione di iOS, l'ultimo supporto dispositivi e l'emulatore usato per ultimo; i modelli AI non sono mai preselezionati.

Eccezione voluta alla regola del Cestino: simulatori, sistemi dei simulatori, modelli Ollama e Homebrew si tolgono con i comandi ufficiali (`xcrun simctl`, `ollama rm`, `brew cleanup`), quindi **non sono ripristinabili** ma si riscaricano o si ricreano; ogni voce lo dice con un'etichetta. Tutto il resto va nel Cestino. Per lo stesso lavoro da Terminale c'è `scripts/pulizia-sviluppo.py`.

### Protezione (senza antivirus)

- **Disinstalla app**: toglie l'app con i file che lascia nella Libreria (preferenze, cache, contenitori, avvio automatico) e trova gli avanzi di app già cancellate. Le app di Apple e l'Xcode in uso non si toccano.
- **Aggiornamenti**: confronta le versioni installate con App Store, aggiornamenti delle app (Sparkle), Homebrew e macOS. Non installa nulla da solo.
- **Backup**: controlla Time Machine (ultimo backup, backup automatici, cartelle escluse, spazio sul disco).
- **Privacy**: chi ha fotocamera, microfono, schermo e Accesso completo al disco, con il pulsante per togliere il permesso; cronologia e cookie dei browser, sito per sito (il browser va chiuso; i file originali vanno nel Cestino, quindi «Ripristina» funziona).
- **Seconda opinione**: confronta l'impronta di un file con VirusTotal (circa 70 antivirus). Serve una chiave gratuita; il file non lascia il Mac.
- **Furti di dati**: controlla una password con Have I Been Pwned (gratis e anonimo) e, con la chiave a pagamento, il tuo indirizzo email.

- **Fotocamera e microfono**: notifica quando si accendono, simbolo accanto all'icona nella barra dei menu e registro di chi li ha usati.
- **Cassaforte**: immagine disco cifrata AES-256 (strumento `hdiutil` di macOS) con password; OmniTools non la conserva.

### Ricerca rapida

Con **⌘K** (o «Cerca» in cima alla barra laterale) si scrive una funzione o un problema, per esempio «il Mac è lento», e si apre la schermata giusta. Le parole riconosciute sono in `Sources/UtilityCore/QuickSearch.swift`.

### Altri strumenti

- **Rete e Wi-Fi**: segnale, rumore, canale, banda, protezione, velocità del collegamento al router, traffico in tempo reale, IP, router, DNS, VPN e proxy; test di velocità con `networkQuality` di Apple (download, upload, latenza, reattività), latenza e pacchetti persi verso router e internet, tempo del DNS, cronologia; reti vicine e affollamento dei canali; app collegate a internet e dispositivi sulla rete; consigli. Il nome della rete richiede il permesso Localizzazione (regola di macOS).
- **Batteria**: capacità massima, cicli, condizione, temperatura, potenza, alimentatore e app che consumano di più; stato del limite di carica di macOS (26.4 e successivi), abitudini di carica dell'ultima settimana e consiglio di impostarlo all'80% se il Mac sta quasi sempre collegato.
- **Manutenzione automatica**: ogni giorno, settimana o mese controlla spazio da liberare, aggiornamenti, backup, disco e batteria e manda una notifica. Non cancella e non installa nulla.

Le chiavi di VirusTotal e Have I Been Pwned stanno nel Portachiavi, come quella di Anthropic.

### Accesso completo al disco

Per misurare anche le cartelle protette da macOS (Mail, Messaggi, alcune cache), aggiungi l'app (o Xcode/Terminale, se la lanci da lì) in **Impostazioni di Sistema › Privacy e sicurezza › Accesso completo al disco**. Senza, quelle cartelle vengono semplicemente saltate.

## Icona

L'icona sta in `Assets/`: il disegno vettoriale `AppIcon.svg`, il PNG da 1024 px e la cartella `AppIcon.iconset` con tutte le misure. Quando l'app sarà impacchettata come `.app`, il file `.icns` si crea sul Mac con:

```bash
iconutil -c icns Assets/AppIcon.iconset -o Assets/AppIcon.icns
```

## Struttura

| Cartella | Contenuto |
|---|---|
| `Sources/UtilityCore` | Logica senza interfaccia: regole di sicurezza, scansione del disco, catalogo pulizia, duplicati, Cestino e registro, elementi all'avvio |
| `Sources/OmniTools` | App SwiftUI: barra laterale e una schermata per modulo |
| `Sources/OmniToolsWidget` | Widget «Salute del Mac» (solo build Xcode, `macOS/project.yml`; non fa parte del pacchetto Swift) |
| `Tests/UtilityCoreTests` | Test del nucleo |

File dell'app sul Mac: `~/Library/Application Support/OmniTools/regole.json` (cosa non toccare mai) e `registro.log` (ogni file spostato nel Cestino).

Il piano completo e le idee per le prossime versioni sono in [PIANO.md](PIANO.md).

## App per iPhone

Nella cartella `iOS/`: doppioni e foto simili nel rullino (iCloud Foto) e nelle cartelle di File/iCloud Drive, riordino per anno e mese. Usa lo stesso motore dell'app per Mac (`UtilityCore`).

```bash
./scripts/ios-project.sh     # installa XcodeGen se manca, genera il progetto e lo apre in Xcode
```

In Xcode: collega l'iPhone, sceglilo come destinazione in alto e premi ⌘R. La prima volta, sull'iPhone: Impostazioni › Generali › VPN e gestione dispositivi › autorizza lo sviluppatore, e attiva la Modalità sviluppatore se richiesta.

Per installarla senza cavo e aggiornarla da sola: TestFlight, vedi [iOS/TESTFLIGHT.md](iOS/TESTFLIGHT.md) (`./scripts/ios-testflight.sh`).
