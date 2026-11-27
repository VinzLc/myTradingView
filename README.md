# MyTradingView

Alternative personnelle à TradingView : une app native SwiftUI pour **Mac** et **iPhone**, pensée pour l'**iPhone Duo** (écran extérieur plié / grand écran intérieur déplié).

## Ce qui est en place

**Graphique** (moteur maison, rendu `Canvas`, aligné au pixel)
- Bougies, Heikin Ashi, barres OHLC, ligne, zone — volume en surimpression
- Échelle de prix automatique, axe du temps intelligent (heures → jours → mois → années selon le zoom)
- Crosshair avec prix et date, légende OHLC de la bougie survolée, étiquette du dernier cours
- Historique chargé automatiquement quand on remonte dans le temps
- Temps réel : Binance en WebSocket ; Yahoo rafraîchi toutes les 10 à 60 s selon l'unité de temps

**Indicateurs** — SMA, EMA, Bollinger, VWAP, RSI, MACD, Stochastique, ATR (conventions Pine Script : EMA/RMA amorcées par une SMA, écart-type de population…). Période, couleur et visibilité sont réglables et sauvegardées.

**Dessins** — lignes de tendance, niveaux horizontaux, retracements de Fibonacci
- Ancrés en temps et en prix : ils restent en place quand on zoome, qu'on charge de l'historique ou qu'on change d'unité de temps
- Création en glissant d'un point à l'autre, ou en touchant / cliquant deux points ; **aimant** optionnel qui accroche les points aux plus hauts, plus bas, ouvertures et clôtures
- Sélection, déplacement, poignées pour remodeler, 7 couleurs, prolongement vers la droite, suppression
- Sur iPhone, un dessin doit d'abord être sélectionné (toucher) pour être déplacé : faire défiler le graphique ne le bouge jamais par accident
- Sauvegardés par symbole

**Alertes de prix**
- « croise », « passe au-dessus de », « passe en dessous de », avec une note facultative
- Création depuis la cloche de la barre d'outils (⌥A sur Mac) ou depuis un niveau horizontal sélectionné
- Ligne pointillée ambre et étiquette 🔔 sur le graphique ; liste des alertes actives et historique des déclenchées (réactivables)
- Notification locale, bannière même app ouverte ; la toucher ouvre le graphique concerné
- Mac : vérifiées tant que l'app tourne, même fenêtre fermée. iPhone : vérifiées app ouverte ; un franchissement survenu pendant que l'app dormait est signalé dès son retour

**Synchro iCloud** (prête, désactivée) — partage de la watchlist, des indicateurs, des dessins et des alertes entre le Mac et l'iPhone via le stockage clé-valeur iCloud. Apple réserve la capability iCloud au programme Apple Developer **payant** : avec une équipe personnelle (gratuite), la synchro reste inactive et les Réglages de l'app affichent « Indisponible ». Voir « Activer iCloud » plus bas.

**Marchés**
- Crypto via **Binance** (sans clé, temps réel)
- Actions, indices, ETF, forex, futures via **Yahoo Finance** (sans clé)
- Unités de temps : 1m, 5m, 15m, 30m, 1h, 4h, 1D, 1W, 1M (le 4h Yahoo est agrégé depuis le 1h, aligné sur l'ouverture de séance)
- Watchlist avec cours et variation en direct, recherche unifiée des deux sources

**Interface adaptative**
- Mac, iPad, iPhone Duo déplié : watchlist en barre latérale + graphique
- iPhone, iPhone Duo plié : graphique plein écran, barre d'outils **en bas** (à portée de pouce), watchlist derrière « retour »
- Plier / déplier bascule d'une disposition à l'autre sans perdre l'état ; 120 Hz ProMotion activé

**Gestes**

| | Mac | iPhone / iPad |
|---|---|---|
| Défiler | glisser, trackpad horizontal, ⇧ + molette | glisser (avec inertie) |
| Zoomer | molette, pincer, trackpad vertical | pincer |
| Crosshair | survol du pointeur | appui long, puis glisser |
| Revenir au présent | double-clic, bouton » | double-tap, bouton » |
| Dessiner | outil choisi, puis glisser ou deux clics | outil choisi, puis glisser ou deux touchers |

**Raccourcis** (Mac, et iPad / Duo avec clavier)

| | |
|---|---|
| ⌘K | rechercher un symbole |
| ⌘I | indicateurs |
| ⌘1 … ⌘9 | unités de temps |
| ⌥T / ⌥H / ⌥F | ligne de tendance / niveau horizontal / Fibonacci |
| ⌘⌫ | supprimer le dessin sélectionné |
| ⌥A / ⇧⌘A | nouvelle alerte / liste des alertes |
| ⌘R / ⌥⌘R | recharger / revenir aux dernières bougies |

## Démarrer

1. Ouvrir `MyTradingView.xcodeproj` dans Xcode.
2. **Mac** : destination « My Mac » → ▶︎ (signature locale, aucun compte requis).
3. **iPhone Duo** : *Signing & Capabilities → Team* = ton compte Apple ; brancher l'iPhone, activer le mode développeur (Réglages → Confidentialité et sécurité → Mode développeur), puis ▶︎. Avec une équipe personnelle, si l'app refuse un jour de s'ouvrir, relance-la depuis Xcode pour renouveler sa signature.
4. Accepter les notifications (demandé à la création de la première alerte).

En ligne de commande, sans ouvrir Xcode (iPhone branché et déverrouillé) :

```sh
xcodebuild -project MyTradingView.xcodeproj -scheme MyTradingView \
  -destination 'generic/platform=iOS' -derivedDataPath build -allowProvisioningUpdates build
xcrun devicectl device install app --device <UDID> build/Build/Products/Debug-iphoneos/MyTradingView.app
```

### Activer iCloud (programme Apple Developer payant)

1. Dans Xcode, *Signing & Capabilities* : choisir l'équipe du programme payant, puis *+ Capability → iCloud* et cocher **Key-value storage** (à faire pour iOS et macOS).
2. Sur Mac, *Signing Certificate* : remplacer « Sign to Run Locally » par **Development**.
3. Lancer d'abord l'app sur l'appareil qui a tes données (le Mac, par exemple) : il les envoie dans iCloud, puis l'autre appareil les récupère.

## Architecture

```
MyTradingView/              App SwiftUI (une seule cible Mac + iOS)
  App/                      Point d'entrée, état racine (AppModel), navigation adaptative,
                            QuoteHub (cotations en direct partagées)
  Chart/                    Moteur de graphique : rendu Canvas, géométrie, gestes, légendes,
                            contrôles de dessin, thème
  Features/                 Écrans : Chart (+ dessins, indicateurs), Watchlist, Alerts, Search, Settings
  Support/                  Persistance (UserDefaults), synchro iCloud, couleurs, formats de date
Packages/TradingCore/       Package Swift sans UI, testable en ligne de commande
  Models/                   Candle, Timeframe, Instrument, Quote
  Data/                     Fournisseurs Binance et Yahoo (REST + WebSocket), traitement des bougies
  Indicators/               Calculs d'analyse technique + moteur d'indicateurs
  Drawings/                 Dessins ancrés en temps / prix, niveaux de Fibonacci
  Alerts/                   Alertes de prix et détection des franchissements
  Chart/                    Viewport (zoom / défilement), correspondance temps ↔ barre,
                            graduations, repères temporels, formats de prix
Config/                     Info.plist (120 Hz), entitlements (sandbox macOS, iCloud)
```

- **Ajouter une source de données** (Polygon, Alpaca, Twelve Data…) : implémenter le protocole `MarketDataProvider` dans `TradingCore/Data`, puis l'enregistrer dans `ProviderRegistry` et `DataSource`.
- **Ajouter un indicateur** : un cas dans `IndicatorKind`, son calcul dans `TA`, sa sortie dans `IndicatorEngine.compute`, et ses paramètres dans `IndicatorEditor`.
- **Ajouter un outil de dessin** : un cas dans `DrawingKind`, sa forme dans `DrawingShapes` (dessin + détection du toucher) et son rendu dans `ChartRenderer.draw(_:in:selected:)`.

## Tests

Le cœur (`TradingCore`) a 54 tests : indicateurs, traitement des bougies, maths du graphique, dessins, alertes, décodage des API, et des tests « live » qui interrogent les vraies API.

```sh
cd Packages/TradingCore
swift test                    # tests hors réseau
LIVE_TESTS=1 swift test       # + appels réels Binance / Yahoo
```

## À savoir

- **Yahoo Finance** est une API non officielle et gratuite, adaptée à un usage personnel. Les cours peuvent être différés selon la place de cotation. L'historique intraday est limité par Yahoo : environ 30 jours en 1m, 60 jours de 5m à 30m, 2 ans en 1h et 4h.
- **Binance** : seulement les paires spot, via les points d'accès publics de données de marché.
- **Synchro** : en cas de modifications simultanées sur les deux appareils, la plus récente l'emporte (comportement du stockage clé-valeur iCloud).
- « TradingView » est une marque déposée : il faudra renommer l'app si elle est un jour distribuée.

## Prochaines étapes possibles

1. Autres outils de dessin : rectangles, canaux parallèles, textes, mesure
2. Alertes sur indicateurs (RSI > 70, croisement de moyennes…) et alertes vérifiées en arrière-plan sur iPhone
3. Plusieurs graphiques côte à côte (Mac, iPhone Duo déplié)
4. Échelle logarithmique ou en %, déplacement vertical, comparaison de symboles
5. Widgets et Live Activities
6. Source de données pro avec clé API stockée dans le trousseau
