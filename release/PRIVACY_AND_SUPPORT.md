# Privacy e assistenza per NeuralNotes

Bozza aggiornata alla build 249. I recapiti, i dati di titolarità e le condizioni dei servizi online vanno confermati prima della pubblicazione dell’informativa. La [guida di assistenza](../SUPPORT.md) è pronta per gli utenti della beta e collega il canale pubblico per le segnalazioni tecniche.

## Testo per la pagina privacy

**Titolare e contatto.** Indicare l’identità del titolare del trattamento, il recapito per esercitare i diritti sui dati e la data di entrata in vigore prima di pubblicare questa pagina.

**Appunti e permessi.** NeuralNotes salva quaderni, immagini, audio, trascrizioni e preferenze sul dispositivo. Puoi usare editor e libreria senza accesso. L’app chiede il permesso per la fotocamera quando scatti o fai una scansione, per il microfono quando avvii una registrazione e per il riconoscimento vocale quando trascrivi. Puoi modificare questi permessi nelle impostazioni di iPadOS.

**Account Apple e iCloud.** L’accesso con Apple è facoltativo. Apple fornisce all’app un identificativo per il tuo accesso e può fornire un indirizzo email, anche protetto dal relay. Se scegli di sincronizzare un quaderno tramite iCloud, il relativo contenuto viene trasferito nel database CloudKit privato del tuo Account Apple. Puoi disattivare la sincronizzazione e gestire le copie separatamente da quelle sul dispositivo.

**Documenti, backup e ripasso.** La preparazione locale delle presentazioni e l’OCR leggono i file selezionati sul dispositivo. L’esportazione invia il file alla destinazione che scegli. I servizi locali di ricerca e ripasso elaborano i contenuti dell’app sul dispositivo.

**Servizi online facoltativi.** Se configuri un motore AI online e avvii una richiesta, la domanda e il materiale selezionato vengono inviati al motore scelto. La ricerca web invia il termine selezionato. Per un eventuale servizio gestito, completare elenco di fornitori, paesi, finalità, basi del trattamento, conservazione e modalità di cancellazione con le condizioni effettive del servizio.

**Controllo dei dati.** Puoi esportare un quaderno in formato nativo o PDF. Puoi scollegare l’Account Apple dall’app e gestire i backup in File e in iCloud. Se è disponibile un profilo del servizio gestito, **Account e servizi → Account NeuralNotes** contiene esportazione e cancellazione dei dati del servizio. Prima della pubblicazione, indicare il canale privato per le richieste sui dati e le tempistiche effettive di conservazione.

## Flussi effettivi da dichiarare

| Funzione | Dati | Destinazione e controllo |
| --- | --- | --- |
| Scrittura locale | Quaderni, immagini, audio, trascrizioni e impostazioni | Contenitore dell’app; nessun account necessario |
| Accesso Apple | Identificativo Apple e, quando restituita, email reale o relay | Account Apple e sessione locale. L’eventuale collegamento remoto usa il gateway configurato |
| Account del servizio gestito | Identificativo, eventuale email e nome visualizzato facoltativo | Auth e database del servizio se attivati. L’infrastruttura email va dichiarata quando è usata |
| Cloud NeuralNotes | Quaderni caricati, versioni, checksum, date e titolo | Storage privato e database; associati all’account |
| Quote AI | Identificativo e contatori d’uso del servizio | Database per quote giornaliere/mensili |
| Richiesta AI | Domanda e contenuto scelto; testo ricavato dalle immagini nelle azioni previste | Gateway e provider configurato. Non dichiarare il provider come attivo prima della verifica |
| Ricerca web | Termine selezionato per la ricerca | Provider e motore di ricerca configurati; è distinta dall’invio delle fonti del quaderno |
| iCloud | Quaderni scelti per sincronizzazione, metadati e revisioni | Database privato CloudKit dell’Account Apple |
| Assistenza | Quanto l’utente invia volontariamente | Canale che sarà effettivamente pubblicato |

Il gateway non aggiunge log delle domande/risposte nel codice applicativo; ciò non dimostra assenza di log presso hosting, SMTP, database e provider. Verificare le loro policy, regioni, contratti e impostazioni. Gli archivi cloud possono includere foto e audio anche se l’utente non li invia direttamente all’AI.

## Manifest e dichiarazioni Store

Il manifest predisposto dichiara nome, email, User ID, contenuti dell’utente, foto/video, audio e interazioni per le funzionalità dell’app; dati collegati all’utente, tracking disabilitato. Il solo uso locale non invia questi dati al backend. Il manifest non sostituisce il questionario privacy di App Store Connect né la verifica dei fornitori effettivi. Controllare anche log tecnici/indirizzi IP e contatti di assistenza quando vengono attivati.

Le API con motivazione obbligatoria sono dichiarate per preferenze locali (`CA92.1`), metadati dei file nel contenitore e dei file scelti dall’utente (`C617.1`, `3B52.1`), verifica dello spazio prima di scrivere/importare/comprimere (`E174.1`) e misurazione dei tempi interni (`35F9.1`). Le nuove registrazioni non conservano più `systemUptime` nel campo legacy `hostStart`: riproduzione e ancore usano `start`/`duration`. I file storici restano compatibili. [Definizioni Apple](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype).

## Conservazione e cancellazione

- Con il servizio gestito attivo, l’utente può esportare i dati dell’account e richiederne la cancellazione dall’app. Il percorso corrente usa una conferma via email, da verificare anche con l’accesso Apple e gli indirizzi relay prima della pubblicazione.
- La cancellazione online è riprendibile e rimuove gli oggetti Storage prima dei dati dell’account; le copie locali/iCloud restano separate.
- Le versioni cloud occupano quota: non dichiarare una retention temporale automatica finché non è implementata e configurata.
- Documentare separatamente retention dei backup database, log hosting, SMTP e provider AI. Non promettere cancellazione istantanea di copie gestite da terzi.
- Configurare un canale per assistenza, richieste sui dati e gestione di cancellazioni rimaste incomplete.

## Pagine pubbliche necessarie

**Privacy:** identità e contatto dell’operatore, scopi, categorie, fornitori/regioni, conservazione, cancellazione e modalità di esercizio delle richieste. Includere condivisione con il provider AI e limiti della trascrizione/ricerca online effettivamente attive.

**Assistenza.** La guida pubblica spiega compatibilità, backup e ripristino. Le segnalazioni tecniche possono passare da GitHub Issues e il feedback beta da TestFlight. Per richieste riguardanti l’account o dati personali, serve un recapito privato e verificato.

Inserire gli URL con `tools/configure_service.py` quando le pagine HTTPS sono pubbliche. L’app e la scheda su App Store Connect devono rimandare alla stessa informativa. [Requisiti Apple sulla privacy](https://developer.apple.com/app-store/app-privacy-details/) · [Cancellazione account](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-app-privacy/).
