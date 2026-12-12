# OmniTools — piano di miglioramento

Sintesi di due revisioni indipendenti (esperto di software per Mac, esperto di sicurezza) svolte sul codice, senza compilarlo. I difetti vanno confermati su un Mac.

## Dove OmniTools è già avanti

- **Sicurezza delle operazioni**: ogni operazione si ripristina con un clic e ci sono regole intoccabili.
- **Spiegazioni chiare in italiano**.
- **Strumenti di sviluppo**: simulatori, emulatori, modelli AI.
- **Funzioni che i concorrenti non hanno insieme**: WhatsApp, Medico del Mac con AI, Rete e Wi-Fi completa, Cassaforte, Furti di dati e VirusTotal senza abbonamento.

## Ondata 1 — correzioni (stabilità e fiducia)

**Sicurezza (gravi)**
1. Controllo sicurezza: un programma firmato senza sviluppatore (firma «ad-hoc», tipica dei malware) oggi risulta «a posto». Validazione stretta della firma.
2. Elementi di avvio: si guarda solo il primo argomento. Con `/bin/sh -c "curl … | sh"` lo script vero non si vede. Analizzare tutti gli argomenti, il proprietario e i permessi dei plist.
3. Estensioni di Chrome: quelle con nome tradotto (`__MSG_`, quasi tutte) sono nascoste. Si controllano solo Chrome e il profilo Default, e mancano i permessi pericolosi.
4. `brew`, `ollama` e `xcrun` sono eseguiti con i permessi di OmniTools: un malware che li sostituisce erediterebbe l'Accesso completo al disco. Va verificata la firma e usato un ambiente pulito, oppure va letto il disco direttamente.
5. SIP e FileVault vanno letti in modo esatto; i profili di configurazione da `system_profiler`.

**Sicurezza (medie)**
- Cassaforte: dire la verità (l'originale resta nelle istantanee e in iCloud), verificare la copia prima di togliere l'originale, chiuderla in automatico a stop, blocco schermo e uscita.
- AI: i dati non fidati (nomi di processi, etichette) vanno separati dalle istruzioni, con i fatti calcolati in locale (firma, Team ID); cartelle escluse dall'AI.
- Disinstallazione: identificativo dell'app validato. Un'app con identificativo `com.google` porterebbe via preferenze e agenti di Chrome e Drive.
- Database dei browser: record di ripristino anche in caso di errore, controllo del browser aperto (`SingletonLock`), pulizia della cartella temporanea.
- Nomi dei processi verificati dal percorso reale e dal Team ID.
- Rete automatica (aggiornamenti, manutenzione) solo con consenso; solo `https`.

**Funzionamento**
- Spostamenti nel Cestino fuori dal thread principale (oggi l'interfaccia si blocca).
- Risultati conservati cambiando schermata.
- Tempo massimo per i comandi esterni.
- Una sola definizione di «spazio libero».
- Notifiche cliccabili; apertura all'accesso senza finestra.
- Pulizia rapida con avviso sulle app aperte.
- Stato reale degli elementi di avvio.
- Monitor più leggero (`libproc` al posto di `ps`, pausa a finestra chiusa).
- Paese dello store e domini degli avanzi.
- «Suggerimenti password» non contati come password rubate.
- Rotazione del registro.

**Piccole aggiunte**
- Pulizia estesa: Mail Downloads, backup iPhone, `.ipsw`, cache delle app sandboxate, `.dmg` già installati.
- File grandi e vecchi.
- SmartDelete: quando cestini un'app, OmniTools propone gli avanzi.

**Interfaccia**
- Barra laterale da 27 voci a 6 sezioni:
  - Panoramica;
  - Spazio;
  - App;
  - Prestazioni;
  - Protezione;
  - Assistente.
- Finestra Impostazioni (⌘,) con Cronologia, Regole e chiavi.
- Testi più chiari: «Controlla un file sospetto», «Password e email rubate», «Controllo periodico».

## Ondata 2 — superare i concorrenti

**Spazio e manutenzione**
1. **Pulizia intelligente + punteggio di salute** (come Smart Care di CleanMyMac): tutte le scansioni sicure in un passo.
2. **Mappa visiva dello spazio** (come DaisyDisk): grafico a cerchi e mappa a riquadri, con la voce «Sistema, istantanee, eliminabile».
3. **Monitor nella barra dei menu** (come iStat Menus): CPU, memoria, rete, disco e processi. Temperature e ventole come funzione sperimentale.
4. **Avvio e sfondo con azioni**: disattivare e riattivare un elemento di avvio (reversibile).
5. **Manutenzione di sistema**: svuota cache DNS, reindicizza Spotlight, ricostruisci «Apri con», verifica disco, istantanee locali.
6. **Estensioni**: Safari, Chrome e simili, Firefox, estensioni di sistema, QuickLook.
7. **Libera spazio dai cloud**: «Rimuovi download» per i file iCloud non aperti da mesi (restano su iCloud).
8. **Strumenti di sviluppo, parte 2**: Docker, versioni di node, python e rust, NDK Android, altri artefatti (`dist`, `.next`, `.venv`, `target`…).
9. **Aggiornamenti** anche per Chrome, Microsoft, Adobe e le app Electron, tramite il catalogo di Homebrew.
10. **Foto simili più veloci** per librerie grandi.

**Protezione** (le funzioni di Objective-See, KnockKnock, BlockBlock e ReiKey, riunite)
11. **Avviso in tempo reale quando un programma si aggiunge all'avvio**, con firma e pulsante «Disattiva».
12. **Inventario completo della persistenza**: estensioni di sistema, kext, plugin di autorizzazione e altro, confrontato con l'ultima volta.
13. **Keylogger**: programmi che leggono la tastiera (event tap), incrociati con i permessi.
14. **Certificati radice aggiunti** (intercettazione del traffico); **DNS, proxy, PAC, `/etc/hosts`**.
15. **App non firmate o non notarizzate**, quarantena rimossa, processi in esecuzione con la loro firma.
16. **Integrità di sistema estesa**: SIP, volume di sistema sigillato, Gatekeeper, FileVault, firewall, aggiornamenti automatici di sicurezza, login automatico, password dopo lo stop, condivisioni e SSH.
17. **Scansione periodica con confronto e rapporto**: notifica solo di ciò che è cambiato.
18. **Dati personali esposti**: codici fiscali, IBAN, chiavi e token in Download, Scrivania e cloud, con proposta di spostarli in Cassaforte. Tutto in locale, mai all'AI.

**Prima apertura guidata** e passaggio a un progetto Xcode (XcodeGen), che sblocca widget, Comandi Rapidi ed estensioni.

## Ondata 3 — più avanti

- **Automazione**: regole automatiche sulle cartelle (come Hazel).
- **Integrazione con macOS**: Comandi Rapidi, widget, rapporto PDF mensile.
- **Distribuzione**: versione inglese; aggiornamento di OmniTools stessa (Sparkle, con Developer ID e notarizzazione).
- **Fotocamera e microfono**: indicazione precisa di quale app usa la fotocamera.
- **Cassaforte**: Touch ID e chiusura dopo N minuti.
- **Password e phishing**: controllo delle password da file esportato, controllo antiphishing degli indirizzi.
- **Wi-Fi**: «gemello cattivo» e ARP spoofing.
- **Rete**: storico delle connessioni.
- **Firewall in uscita**: solo con autorizzazione Apple (NetworkExtension e Developer ID).

## Cosa non si può fare senza autorizzazioni speciali di Apple

| Cosa | Perché |
|---|---|
| Bloccare in tempo reale esecuzioni e scritture | Richiede Endpoint Security, con approvazione di Apple |
| Firewall che blocca | Richiede NetworkExtension |
| Scansione all'accesso e protezione anti-manomissione | Richiede le stesse autorizzazioni |

Il motore antivirus è compensato da XProtect di Apple più VirusTotal.

## Decisioni dell'utente

- Nomi dei file verso l'AI: _da decidere_.
- Eccezioni «non ripristinabili» (istantanee, disattivazione con launchctl, Docker, rimozione dei download cloud): _da decidere_.
