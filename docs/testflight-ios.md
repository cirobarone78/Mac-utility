# OmniTools per iPhone e iPad: da TestFlight all'App Store

Guida passo passo, senza dare nulla per scontato. Tutto si fa sul Mac, nel Terminale e nel sito App Store Connect.

**Che cos'è TestFlight.** È l'app di Apple che installa OmniTools sul tuo iPhone e iPad senza cavo e la aggiorna da sola. Ogni build caricata dura 90 giorni. Per gli **utenti interni** (tu e chi aggiungi al tuo team) non serve la revisione di Apple; per gli **utenti esterni** (fino a 10.000 persone, con un link) serve una revisione leggera della prima build.

**L'app ora gira su iPhone e su iPad**: su iPhone solo in verticale, su iPad in tutte le rotazioni e in Split View.

Indice: 1. Una volta sola · 2. Caricare una build · 3. Tester · 4. Screenshot · 5. Scheda dell'App Store · 6. Invio alla revisione · 7. Se qualcosa va storto

---

## 1. Una volta sola

### 1.1 Xcode collegato al tuo account

Apri Xcode › Impostazioni (⌘,) › **Account** › aggiungi il tuo Apple ID con il team dello sviluppatore (lo stesso degli altri tuoi progetti). Serve l'iscrizione all'Apple Developer Program attiva.

### 1.2 Il nome dell'app, prima di tutto

Il nome sull'App Store deve essere **unico al mondo**. «OmniTools» quasi certamente è già preso. Proposta: **«OmniTools Pulizia»**; se è occupato, **«OmniTools – Doppioni e spazio»**. Sul telefono, sotto l'icona, comparirà comunque «OmniTools». Il nome si può cambiare in seguito, ma conviene deciderlo ora.

### 1.3 Creare l'app su App Store Connect

1. Vai su [appstoreconnect.apple.com](https://appstoreconnect.apple.com) › **App** › pulsante **+** › **Nuova app**.
2. Compila:
   - **Piattaforme**: iOS (vale per iPhone e iPad insieme).
   - **Nome**: quello scelto al punto 1.2.
   - **Lingua principale**: Italiano.
   - **ID pacchetto (Bundle ID)**: **app.omnitools.ios**. Se non compare nell'elenco, lancia una volta lo script del punto 2 (lo registra lui) oppure crealo da [developer.apple.com](https://developer.apple.com/account) › Certificates, Identifiers & Profiles › Identifiers › **+** › App IDs.
   - **SKU**: un codice tuo qualsiasi, per esempio `omnitools-ios` (non lo vede nessuno).
   - **Accesso utente**: Accesso completo.
3. Premi **Crea**.

### 1.4 TestFlight sul telefono e sull'iPad

Su ogni dispositivo che userai per provare l'app, installa **TestFlight** dall'App Store e accedi con lo stesso Apple ID che hai messo nel gruppo di test (punto 3).

---

## 2. Caricare una build

### Strada consigliata: lo script

Apri il Terminale e scrivi:

```bash
cd ~/Documents/Mac-utility
./scripts/archive-ios.sh
```

(Se il progetto sta in un'altra cartella, cambia la prima riga. Anche il vecchio comando `./scripts/ios-testflight.sh` funziona: fa esattamente la stessa cosa.)

Lo script, da solo:
- installa XcodeGen se manca e genera il progetto;
- trova il tuo **Team** dal certificato di sviluppo sul Mac;
- prepara l'app in versione definitiva (Release) con un **numero di build sempre nuovo** (data e ora);
- la firma con il tuo team (certificati gestiti in automatico);
- la carica su App Store Connect.

Alla fine scrive «Caricata la build …». Dopo **5-15 minuti** di elaborazione Apple manda un'email e la build compare in App Store Connect › la tua app › **TestFlight**.

**Se lo script dice «Team non trovato»**: apri [developer.apple.com/account](https://developer.apple.com/account) › Membership, copia il **Team ID** (10 lettere e numeri) e lancia:

```bash
OMNITOOLS_TEAM=XXXXXXXXXX ./scripts/archive-ios.sh
```

**Solo il pacchetto, senza caricarlo**: `./scripts/archive-ios.sh --export` lascia il file `.ipa` nella cartella `build/ios/export`.

### Strada alternativa: con Xcode, a mano

Utile se lo script si blocca e vuoi vedere l'errore in chiaro.

1. Nel Terminale: `./scripts/ios-project.sh` (genera il progetto e apre Xcode).
2. In Xcode, in alto al centro, come destinazione scegli **Any iOS Device (arm64)** (non un simulatore).
3. A sinistra clicca sul progetto › target **OmniToolsiOS** › **Signing & Capabilities**: spunta «Automatically manage signing» e scegli il tuo **Team**. Fai lo stesso per il target **OmniToolsWidgetiOS** (il widget): Xcode registra da sé il suo ID `app.omnitools.ios.widget`.
4. Sempre nel target, scheda **General**: nel campo **Build** metti, uguale in tutti e due i target, un numero più alto di quello caricato l'ultima volta (per esempio la data e l'ora, `202612131530`). Apple rifiuta un numero già usato. Attenzione: rigenerando il progetto il campo torna a «1», quindi va ricontrollato ogni volta.
5. Menu **Product › Archive**. Al termine si apre l'**Organizer** con l'archivio appena creato.
6. **Distribute App** › **App Store Connect** (nelle versioni recenti: «TestFlight & App Store») › **Upload** › lascia le opzioni proposte e la firma automatica › **Upload**.

### Domanda sulla crittografia

Non dovrebbe comparire: l'app dichiara già di non usare crittografia soggetta a export. Se App Store Connect la chiede comunque, rispondi **No** (usa solo funzioni standard del sistema).

---

## 3. Tester

### Interni (tu e il tuo team): nessuna revisione

1. App Store Connect › la tua app › **TestFlight** › **Test interni** › **+** › crea un gruppo (per esempio «Io»).
2. Aggiungi il tuo account (e quelli dei collaboratori che hai inserito in Utenti e accessi).
3. Spunta **Distribuzione automatica**: ogni nuova build arriva da sola ai tester del gruppo.
4. Sull'iPhone e sull'iPad, apri TestFlight › OmniTools › **Installa**.

### Esterni (colleghi, amici): una revisione leggera

1. **TestFlight** › **Test esterni** › **+** › crea un gruppo.
2. Aggiungi le persone per email, oppure attiva il **link pubblico** e mandalo a chi vuoi.
3. Compila «**Cosa testare**» con il testo pronto in [app-store-metadata-ios.md](app-store-metadata-ios.md) e le **informazioni per la revisione beta** (email di contatto [EMAIL], nessun account demo).
4. Aggiungi la build al gruppo › **Invia per la revisione**. Di solito Apple risponde in uno o due giorni; le build successive della stessa versione spesso non richiedono un'altra revisione.

---

## 4. Screenshot

Servono per la scheda dell'App Store (non per TestFlight). Apple chiede:

- **iPhone 6,9 pollici** (obbligatori): dal simulatore «iPhone … Pro Max» più recente;
- **iPad 13 pollici** (obbligatori ora che l'app gira anche su iPad): dal simulatore «iPad Pro 13 pollici».

Da 1 a 10 immagini per tipo; per le altre misure Apple riduce da sola queste.

Come farli:
1. `./scripts/ios-project.sh` per aprire Xcode.
2. In alto scegli come destinazione il simulatore (per esempio iPhone Pro Max), poi **⌘R**: si apre il simulatore con l'app.
3. Nel simulatore, prepara la schermata (servono foto di prova: trascina qualche immagine dal Finder sulla finestra del simulatore per metterla nella sua app Foto, anche due copie della stessa per avere dei doppioni).
4. **⌘S** nel simulatore: lo screenshot finisce sulla Scrivania, già alla misura giusta.
5. Ripeti con il simulatore iPad Pro 13 pollici, sia in verticale sia in orizzontale se vuoi.

Cosa mostrare, in quest'ordine: i doppioni trovati nella sezione Foto · la sezione Cartelle con il riordino per anno e mese e il tasto Ripristina (è ciò che distingue OmniTools dalle tante app «pulisci foto») · la sezione Spazio · la schermata Info con «Nulla viene eliminato senza la tua conferma».

**Attenzione**: nella sezione Spazio non fotografare la voce «WhatsApp» (è un marchio di altri e negli screenshot porta al rifiuto): scegli «Video grandi» o «Screenshot». Niente foto di pazienti né di persone riconoscibili.

---

## 5. Scheda dell'App Store

App Store Connect › la tua app › la versione **1.0** in preparazione (colonna a sinistra, «App iOS»). Tutti i testi da incollare sono in [app-store-metadata-ios.md](app-store-metadata-ios.md).

### 5.1 Testi e immagini (pagina della versione)
- Screenshot iPhone e iPad (punto 4).
- Testo promozionale, Descrizione, Parole chiave: in **Italiano**; poi in alto a destra aggiungi la lingua **Inglese (Stati Uniti)** o **(Regno Unito)** e incolla i testi in inglese.
- **URL di assistenza**: [URL]. **URL di marketing**: facoltativo.
- **Copyright**: anno e nome del titolare.

### 5.2 Informazioni sull'app
- **Sottotitolo** (per lingua) e **Categoria**: Utility.
- **Classificazione per età**: rispondi **No / Nessuno** a ogni domanda (niente violenza, contenuti per adulti, gioco d'azzardo, chat tra utenti, accesso libero al web). Risultato: **4+**.

### 5.3 Privacy dell'app
1. **URL della politica sulla privacy**: [URL]. Prima pubblica il testo di [privacy-ios.md](privacy-ios.md) su una pagina web raggiungibile (il tuo sito, o una pagina GitHub) e sostituisci [EMAIL] con la tua email di contatto.
2. **Raccolta dei dati** › Inizia › alla domanda «Tu o i tuoi partner raccogliete dati da questa app?» rispondi **No, non raccogliamo dati da questa app**. È vero: l'app non ha funzioni di rete, non ha account né statistiche, e i dati che usa (impronte delle foto, registro) restano sul dispositivo. Per Apple «raccogliere» significa trasmettere fuori dal dispositivo.
3. **Pubblica**. Sulla scheda comparirà «Dati non raccolti».

Questa risposta deve combaciare con il «manifesto della privacy» già dentro l'app e con l'informativa: se un giorno l'app aggiungesse funzioni in rete, vanno aggiornate tutte e tre.

### 5.4 Prezzi e disponibilità
- **Prezzo**: Gratis, oppure la fascia di prezzo che scegli (per vendere serve il contratto «App a pagamento» firmato in Contratti, con dati bancari e fiscali).
- **Disponibilità**: tutti i Paesi o quelli che preferisci.

---

## 6. Invio alla revisione

Quando le prove con TestFlight bastano:

1. Pagina della versione 1.0 › sezione **Build** › **+** › scegli la build provata in TestFlight.
2. **Informazioni per la revisione dell'app**: nome, telefono, email [EMAIL]; togli la spunta «Accesso richiesto» (non c'è login); nel campo **Note** incolla la nota in inglese da [app-store-metadata-ios.md](app-store-metadata-ios.md).
3. **Rilascio della versione**: «Rilascia manualmente» se vuoi scegliere tu il giorno, altrimenti automatico. Per gli **aggiornamenti** futuri (non per la prima uscita) c'è anche il **Rilascio graduale in 7 giorni**: l'aggiornamento automatico arriva a una parte degli utenti per volta, mentre chi lo cerca lo scarica subito.
4. In alto: **Aggiungi per la revisione** › **Invia alla revisione dell'app**.

Di solito Apple risponde entro uno o due giorni. Lo stato passa da «In attesa di revisione» a «In revisione» e poi a «Pronta per la distribuzione» (oppure arriva un messaggio nel Centro risoluzioni).

### Se Apple respinge l'app: i casi più probabili

| Motivo citato | Che cosa vuol dire | Che cosa fare |
|---|---|---|
| **2.5.1** (API non pubbliche) | La sezione Spazio legge la dimensione esatta delle foto con un metodo che Apple non documenta | Chiedere la piccola modifica già prevista: si usa solo la stima della dimensione. Poi nuova build e nuovo invio |
| **2.3** (testi) | Testi o immagini con promesse esagerate o marchi di altri | Togliere la parola o l'immagine indicata e reinviare (non serve una nuova build se tocca solo i testi) |
| **4.3** (app simile a tante altre) | Categoria affollata | Rispondere nel Centro risoluzioni spiegando le funzioni distintive: riordino per anno e mese nelle cartelle di File, registro con Ripristina, nessun dato raccolto; mettere quelle schermate per prime negli screenshot |
| **Nome** troppo simile a un'altra app | — | Cambiare il nome nella scheda e reinviare |

Rispondi sempre dal **Centro risoluzioni**, con calma e in inglese semplice: spesso basta una spiegazione.

---

## 7. Se qualcosa va storto

| Messaggio | Cosa fare |
|---|---|
| `No Accounts` / `No signing certificate` | Xcode › Impostazioni › Account: accedi con il tuo Apple ID, seleziona il team e premi «Download Manual Profiles» |
| `Team non trovato` | Lancia con `OMNITOOLS_TEAM=…` davanti (punto 2) |
| `No profiles for 'app.omnitools.ios'` | Esegui una volta `./scripts/ios-project.sh` e in Xcode › Signing & Capabilities scegli il Team: Xcode registra l'ID |
| `Error Downloading App Information` / app non trovata | Manca il punto 1.3: crea l'app su App Store Connect con lo stesso Bundle ID |
| `The bundle version must be higher` | Con lo script: rilancialo (usa data e ora). Con Xcode: alza il numero nel campo Build (punto 2, passo 4) |
| `Archivio non riuscito` | Apri il progetto in Xcode (strada alternativa) e ripeti Product › Archive: l'errore compare per esteso a sinistra |
| Email di Apple con `ITMS-91053` (privacy manifest) | Il file della privacy nell'app non è stato incluso: segnalalo a chi cura il progetto prima di ricaricare |
| Email con `ITMS-90474` (orientamenti iPad) | Il progetto non dichiara le rotazioni per iPad: segnalalo, è una riga del file di progetto |
| La build resta «In elaborazione» | Normale per qualche minuto; Apple manda un'email quando è pronta |
| La build non compare in TestFlight sul telefono | Controlla di essere nel gruppo di test con lo stesso Apple ID dell'app TestFlight, e che la build sia aggiunta al gruppo |
