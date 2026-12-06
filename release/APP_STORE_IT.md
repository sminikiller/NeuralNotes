# NeuralNotes su App Store

Scheda italiana preparata a partire dalla beta **1.0.0 (249)**, compilata per iPadOS 17 o successivo. La 249 è attiva per i tester interni. La versione pubblica e le sue funzioni online dipendono dalla configurazione finale descritta nel [percorso di produzione](DELIVERY.md). [Stato della build Apple](https://github.com/sminikiller/NeuralNotes/actions/runs/47169317816).

La bozza su App Store Connect è la versione **1.0**, in preparazione. Descrizione, testo promozionale, parole chiave e URL di assistenza sono stati salvati e riletti dalla scheda italiana. [Conferma della bozza](https://github.com/sminikiller/NeuralNotes/actions/runs/47685441053).

## Metadati italiani

| Campo | Valore proposto |
| --- | --- |
| Nome | NeuralNotes |
| Sottotitolo | Appunti, PDF e studio |
| Categoria primaria | Istruzione |
| Categoria secondaria | Produttività |
| Piattaforma | iPad |
| Parole chiave | appunti,quaderni,pdf,powerpoint,pencil,lezioni,trascrizione,flashcard,studio,mappe |
| URL di assistenza | https://github.com/sminikiller/NeuralNotes/blob/codex/photo-perspective-sync-center/SUPPORT.md |

### Descrizione

Scrivi a mano, raccogli documenti e ripassa sul tuo iPad. Con NeuralNotes puoi tenere il materiale di una lezione accanto agli appunti e ritrovare il punto in cui avevi smesso di leggere.

- Crea quaderni e organizza le materie in cartelle. Personalizza copertina, simbolo e carta anche dopo la creazione.
- Scrivi con Apple Pencil, scegli penne ed evidenziatori e usa livelli, forme, righello e goniometro. Seleziona un gruppo di tratti per spostarlo, ruotarlo o copiarlo.
- Annota un PDF oppure affianca PDF e presentazioni PowerPoint agli appunti. Cerca il testo disponibile e inserisci una porzione della pagina come immagine.
- Importa foto, raddrizza la prospettiva e ritaglia nello stesso pannello. Puoi riaprire la foto e correggerla in seguito.
- Registra una lezione o importa un audio da File. Ritrova un punto della registrazione dagli appunti, trascrivi nelle lingue supportate e correggi o esporta il testo.
- Costruisci mappe ed elenchi, organizza i capitoli e copri le risposte con lo scotch per ripassare. Usa flashcard, quiz e gli esercizi della guida integrata.
- Condividi un PDF o salva un backup modificabile del quaderno. La sincronizzazione iCloud è facoltativa e usa il tuo Account Apple.

Puoi creare e modificare quaderni in locale senza accedere. Microfono, fotocamera e riconoscimento vocale vengono richiesti quando scegli le relative funzioni.

### Testo promozionale

Scrivi con Apple Pencil, consulta PDF e slide accanto al foglio e trasforma gli appunti in mappe, flashcard e sessioni di ripasso.

## Screenshot iPad

Usa immagini del simulatore iPad Pro 13″ oppure dell’iPad con contenuti dimostrativi. Le risoluzioni accettate per questo formato includono 2064 × 2752 px in verticale e 2752 × 2064 px in orizzontale. [Specifiche Apple](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications).

Ordine della galleria

1. [Libreria](screenshots/01-libreria.png) con più quaderni e copertine.
2. [Editor](screenshots/02-appunti.png) con appunti di una lezione e strumenti di scrittura.
3. [Mappa](screenshots/03-mappe.png) sul foglio.
4. [Guida](screenshots/04-guida.png) con esercizi interattivi.

Le immagini sono PNG RGB originali, **2064 × 2752 px**, estratti dalla stessa revisione applicativa della 249. I quaderni e i testi sono dimostrativi. Il [collaudo della galleria](https://github.com/sminikiller/NeuralNotes/actions/runs/47684275996) conserva gli originali e i tre test UI superati. Apple ha elaborato e associato tutte e quattro le immagini alla bozza italiana per iPad 13″. [Conferma da App Store Connect](https://github.com/sminikiller/NeuralNotes/actions/runs/47686397254).

## Note per App Review

NeuralNotes è un’app iPad. All’avvio è possibile creare e usare un quaderno senza login.

1. Toccare **Nuovo quaderno**, scegliere il nome, salvare e aprire l’editor. Scrivere o inserire una casella di testo, poi provare **Annulla**.
2. Toccare il **+ cerchiato → Studio** per provare mappe, elenchi e ripasso. **⋯ → Guida completa** apre i tutorial nell’editor.
3. Per il lettore affiancato, aprire **Documento di riferimento**, selezionare un PDF o PowerPoint da File e usare **Ritaglia** per inserire una porzione negli appunti.
4. Le richieste di microfono, fotocamera e riconoscimento vocale si attivano dalle rispettive funzioni. L’audio in background supporta una registrazione avviata esplicitamente dall’utente.
5. **Libreria → Account e servizi** contiene accesso Apple, iCloud, motore AI, privacy, assistenza e recupero. Per verificare iCloud, chiudere il quaderno prima di sincronizzarlo. Per eventuali servizi gestiti inclusi nella build pubblica, aggiungere l’accesso di prova e i relativi passaggi a queste note.

## Campi da completare su App Store Connect

- URL privacy con titolare, contatto e condizioni effettive. [Testo e dichiarazioni privacy](PRIVACY_AND_SUPPORT.md).
- URL di assistenza e recapito di risposta per gli utenti. [Guida di assistenza](../SUPPORT.md).
- Recapiti per i revisori e inserimento delle note di collaudo.
- Questionari privacy, età, crittografia e disponibilità territoriale, in base alla build scelta. [Campi App Store Connect](https://developer.apple.com/help/app-store-connect/reference/app-information/required-localizable-and-editable-properties/).
- Build di produzione da selezionare in Distribuzione. La bozza Apple mostra `1.0` e la beta corrente usa `1.0.0`. Verificare la corrispondenza con la build finale prima di inviarla ad App Review. [Procedura Apple](https://developer.apple.com/help/app-store-connect/manage-submissions-to-app-review/submit-an-app/).
