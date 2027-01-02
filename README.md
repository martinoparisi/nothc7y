# nothc7y

App macOS per la notch del MacBook. Da chiusa mostra cosa sta succedendo (musica, carica, volume, avvisi); al passaggio del mouse si apre un pannello con i limiti delle AI, il player e i controlli di sistema.

App personale, non sandbox e basata su API private di macOS: non è pensata per l'App Store.

## Requisiti

- macOS 14 o successivo (sviluppata e provata su macOS 27, MacBook Air con notch)
- Xcode con Swift 6, [xcodegen](https://github.com/yonaskolb/XcodeGen)
- Facoltativa: un'identità di firma «Apple Development» (vedi [Build e installazione](#build-e-installazione)). Senza, la build è firmata ad-hoc e il permesso Accessibilità va ridato a ogni ricompilazione

## Funzioni

### Notch chiusa
- **In riproduzione**: copertina a sinistra, barre a destra che seguono bassi, medi e alti della musica (tap audio di Core Audio; senza segnale tornano a un'animazione). Se l'audio esce su un altro dispositivo (es. Spotify Connect) compare l'icona AirPlay.
- **Cambio brano**: titolo e artista ai lati della notch.
- **HUD di volume, luminosità schermo e tastiera** al posto di quello di macOS (serve Accessibilità). Passi da 1/16, ⌥⇧ per i quarti di passo, ⌥ da solo apre le Impostazioni di Sistema giuste.
- **Carica**: avviso quando colleghi il cavo (percentuale, watt, tempo alla carica completa) e a carica completa; opzione per tenere il tempo rimanente ai lati per tutta la carica.
- **Batteria scarica** al 20% e al 10%.
- **Uscita audio**: avviso quando cambia (AirPods, casse…), con la batteria di auricolari e custodia.
- **Limiti AI**: avviso quando un limite supera le soglie (80% e 95%, regolabili) e quando torna libero; opzione per mostrare il limite più alto quando non suona niente.
- **Claude Code**: «ha finito», «chiede l'ok», «ti aspetta», e uno spinner mentre lavora (vedi [Avvisi da script e Claude Code](#avvisi-da-script-e-claude-code)).
- **Download finiti e screenshot** nuovi, che possono finire nella mensola.
- **Dispositivi Bluetooth** (mouse, tastiera, trackpad) con la batteria bassa.
- **Mac sempre sveglio**: tazzina nella notch quando è attivo. Tiene acceso anche lo schermo, così non partono salvaschermo e blocco per inattività; chiudere il coperchio o bloccare a mano funziona come sempre.
- **Calendario**: avviso 5 minuti prima del prossimo evento.
- **CPU o temperatura alte**.
- **Più cose insieme**: se c'è più di un'attività la notch si divide, come la Dynamic Island: la prima resta nella notch, la seconda esce in una bolla a destra, la terza a sinistra. Quante mostrarne (da 1 a 3) si sceglie in Impostazioni › Attività.
- Avvisi solo in orizzontale, animazioni stile Dynamic Island, notch trasparente da ferma (niente rettangolo nero nelle registrazioni), copertina nascosta con app a tutto schermo.
- **Mac senza notch**: la notch virtuale resta visibile anche da ferma; sparisce con le app a tutto schermo (se è attivo «Nascondi la copertina con app a tutto schermo») o spegnendola in Impostazioni › Generale.
- **Swipe con due dita** sul trackpad, sopra la notch o il pannello: a sinistra brano successivo, a destra precedente. Si spegne in Impostazioni › Notch.

### Pannello aperto
Si apre passando col mouse, con un clic o con la scorciatoia (default ⌃⌥⌘N). Le sezioni si possono riordinare, si dividono lo spazio in base a cosa è acceso (se non bastano le colonne vanno su più righe) e scorrono se lo schermo è troppo basso.
- **Limiti AI** di Claude, AGY (Antigravity) e ChatGPT (Codex): percentuale usata o rimanente, ora di reset, proiezione «finisce ~HH:MM» se al ritmo attuale il limite finisce prima del reset, storico al passaggio del mouse. Il clic apre la pagina di utilizzo del servizio. Quali AI mostrare si sceglie in Impostazioni › Limiti AI.
- **Accesso alle AI**: se manca l'accesso a Claude Code o Codex, la card mostra «Accedi»: apre il Terminale con `claude auth login` o `codex login` e carica i limiti appena l'accesso è completato. C'è anche in Impostazioni › Limiti AI.
- **Player**: copertina, titolo che scorre se lungo, play/pausa, avanti, indietro, avanzamento; testi sincronizzati da [LRCLIB](https://lrclib.net).
- **Controlli**: slider di volume, luminosità schermo e tastiera, selettore dell'uscita audio.
- **Batteria**: percentuale e tempo rimanente; il clic attiva o disattiva il risparmio energetico (la prima volta chiede la password admin e installa `/etc/sudoers.d/nothc7y`, limitato a `pmset -a lowpowermode 0|1`).
- **Mensola file**: trascina file sulla notch per parcheggiarli; poi trascinali fuori, aprili o mandali via AirDrop. Salva riferimenti, non copie.
- **Prossimo evento** del calendario (24 h).
- **Statistiche**: CPU, memoria, rete, stato termico. Ogni riquadro si può spegnere e riordinare in Impostazioni › Pannello.
- **Dispositivi Bluetooth** con il livello della batteria.

### Altro
- Icona nella barra dei menu con i limiti AI in testo, «Mac sempre sveglio», apri/chiudi pannello.
- Comandi Rapidi, Spotlight e Siri: azioni «Limiti AI» e «Apri o chiudi il pannello della notch».
- Impostazioni native in 6 tab (Generale, Notch, Pannello, Attività, Limiti AI, Info): quasi ogni funzione si può spegnere.
- Notch virtuale sugli schermi senza notch.
- Una sola copia alla volta: avviandone un'altra (es. la build di Xcode con quella in `/Applications` già aperta) la precedente si chiude. Altre app per la notch, come boringNotch, vanno chiuse a mano: si disegnerebbero sopra.

## Fonti dei dati

| Dato | Fonte |
|---|---|
| In riproduzione | MediaRemote, tramite `MediaBridge` (dylib caricata da `/usr/bin/perl`: da macOS 15.4 MediaRemote risponde solo ai processi Apple) |
| Limiti Claude | token di Claude Code nel Portachiavi (`Claude Code-credentials`) → `api.anthropic.com/api/oauth/usage` |
| Limiti ChatGPT | `~/.codex/auth.json` → `chatgpt.com/backend-api/wham/usage` |
| Limiti AGY | `agy usage --json` |
| Luminosità schermo / tastiera | DisplayServices / CoreBrightness (private) |
| Batteria AirPods | `system_profiler SPBluetoothDataType` |
| Testi | lrclib.net (solo titolo, artista, album e durata, solo col player visibile) |
| Calendario | EventKit (chiede il permesso la prima volta) |

I token restano sul Mac, vanno solo al loro servizio e **non vengono mai rinnovati** dall'app (rinnovarli sloggherebbe la CLI): se scadono il pannello propone di accedere di nuovo con la CLI ufficiale. I limiti sono in cache su disco con backoff sui 429.

## Permessi

- **Accessibilità**: per intercettare i tasti di volume e luminosità e nascondere l'HUD di macOS. Senza, la notch mostra comunque i cambi ma compare anche l'HUD di sistema.
- **Calendario**: per il prossimo evento.
- **Cattura audio**: per le barre reali (l'audio viene analizzato al momento e scartato).

## Build e installazione

Senza configurazione l'app è firmata ad-hoc con bundle id `com.example.nothc7y`: funziona, ma macOS lega il permesso Accessibilità alla firma e a ogni ricompilazione va ridato. Per firmare con la tua identità crea `Local.xcconfig` (ignorato da git) accanto a `project.yml`:

```
BUNDLE_ID_PREFIX = com.tuonome
CODE_SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = IL_TUO_TEAM_ID
```

Poi:

```bash
xcodegen generate
xcodebuild -scheme nothc7y -derivedDataPath build/dd test                          # test
xcodebuild -scheme nothc7y -configuration Release -derivedDataPath build/dd build   # build
ditto build/dd/Build/Products/Release/nothc7y.app /Applications/nothc7y.app
open /Applications/nothc7y.app --args -NCLaunchAtLogin YES                         # una volta: apri al login
```

## Avvisi da script e Claude Code

Lo script `nothc7y-notify` è dentro l'app:

```bash
/Applications/nothc7y.app/Contents/Resources/nothc7y-notify "Build ok" "Titolo"
```

Chiama lo schema URL `nothc7y://notify?text=…&title=…` ed esce sempre con 0, anche se l'app non gira.

Per Claude Code, aggiungi l'hook a `~/.claude/settings.json` sugli eventi `Stop` e `Notification` (avvisi) e `UserPromptSubmit` (spinner mentre lavora):

```json
{ "type": "command", "command": "/Applications/nothc7y.app/Contents/Resources/nothc7y-notify --claude 2>/dev/null || true" }
```

## Struttura

```
Sources/
  App.swift, Intents.swift, Prefs.swift, SettingsView.swift
  Notch/      pannello, viste, Hub (servizi + stato della UI)
  Services/   media, audio, luminosità, batteria, event tap, calendario, file, statistiche
  Usage/      fetch e parsing dei limiti AI
MediaBridge/  dylib per MediaRemote
Resources/    icone, nothc7y-notify
Tests/        test della logica pura (parsing, soglie, carica, avvisi)
Tools/        make-icon.swift
```

## Debug

Argomenti di lancio per vedere uno stato senza usare il mouse: `open nothc7y.app --args -NCDebugState <stato>`, con `expanded`, `hud`, `charging`, `track`, `alert`, `lowbattery`, `settings`, `shelf`, `airpods`, `notice`, `download`, `awake`, `split` (tre attività insieme) e altri (vedi `Hub.debug`).

`-NCDebugState openbench -NCDebugLog <file>` apre e chiude il pannello cinque volte e scrive quanti fotogrammi si perdono.

Autotest con log: `-NCDebugState hovertest|keytest|hotkeytest -NCDebugLog <file>`. `hovertest` e `keytest` muovono il puntatore e premono tasti veri: non lanciarli mentre usi il Mac.

## Licenza

[PolyForm Noncommercial 1.0.0](LICENSE.md): puoi scaricare, usare, modificare e ridistribuire nothc7y solo per scopi non commerciali. Chi la ridistribuisce, anche modificata, deve includere la licenza (o il suo link) e la riga `Required Notice` in fondo a `LICENSE.md`. Non si può vendere. Il codice è pubblico, ma non è una licenza open source.
