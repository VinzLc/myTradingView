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

**Raccourcis** (Mac, et iPad / Duo avec clavier) : ⌘K rechercher, ⌘I indicateurs, ⌘1…⌘9 unités de temps, ⌘R recharger, ⌥⌘R revenir aux dernières bougies.

## Démarrer

1. Installer **Xcode** depuis l'App Store (il n'y a que les Command Line Tools sur ce Mac pour l'instant, et ils ne suffisent pas pour compiler une app iPhone).
2. Ouvrir `MyTradingView.xcodeproj`.
3. **Mac** : destination « My Mac » → ▶︎. Signature locale, aucun compte développeur requis.
4. **iPhone Duo** : cible *MyTradingView* → *Signing & Capabilities* → choisir ton *Team* (un compte Apple gratuit suffit pour ton propre appareil). Brancher l'iPhone, activer le mode développeur (Réglages → Confidentialité et sécurité), puis ▶︎.
5. Pour tester la disposition dépliée sans l'appareil : simulateur iPad mini. Pour la disposition pliée : n'importe quel simulateur iPhone.

## Architecture

```
MyTradingView/              App SwiftUI (une seule cible Mac + iOS)
  App/                      Point d'entrée, état racine (AppModel), navigation adaptative
  Chart/                    Moteur de graphique : rendu Canvas, gestes, légendes, thème
  Features/                 Écrans : Chart, Watchlist, Search, Settings
  Support/                  Couleurs, persistance (UserDefaults), formats de date
Packages/TradingCore/       Package Swift sans UI, testable en ligne de commande
  Models/                   Candle, Timeframe, Instrument, Quote
  Data/                     Fournisseurs Binance et Yahoo (REST + WebSocket), traitement des bougies
  Indicators/               Calculs d'analyse technique + moteur d'indicateurs
  Chart/                    Viewport (zoom / défilement), graduations, repères temporels, formats de prix
Config/                     Info.plist (120 Hz), entitlements macOS (sandbox + réseau sortant)
```

- **Ajouter une source de données** (Polygon, Alpaca, Twelve Data…) : implémenter le protocole `MarketDataProvider` dans `TradingCore/Data`, puis l'enregistrer dans `ProviderRegistry` et `DataSource`.
- **Ajouter un indicateur** : un cas dans `IndicatorKind`, son calcul dans `TA`, sa sortie dans `IndicatorEngine.compute`, et ses paramètres dans `IndicatorEditor`.

## Tests

Le cœur (`TradingCore`) a 40 tests : indicateurs, traitement des bougies, maths du graphique, décodage des API, et des tests « live » qui interrogent les vraies API.

```sh
cd Packages/TradingCore
swift test                    # avec Xcode installé
LIVE_TESTS=1 swift test       # + appels réels Binance / Yahoo
```

Avec les Command Line Tools seuls, il faut indiquer où se trouve Swift Testing :

```sh
CLT=/Library/Developer/CommandLineTools
swift test -Xswiftc -F -Xswiftc $CLT/Library/Developer/Frameworks \
  -Xswiftc -plugin-path -Xswiftc $CLT/usr/lib/swift/host/plugins/testing \
  -Xlinker -rpath -Xlinker $CLT/Library/Developer/Frameworks \
  -Xlinker -rpath -Xlinker $CLT/Library/Developer/usr/lib
```

## À savoir

- **Yahoo Finance** est une API non officielle et gratuite, adaptée à un usage personnel. Les cours peuvent être différés selon la place de cotation. L'historique intraday est limité par Yahoo : environ 30 jours en 1m, 60 jours de 5m à 30m, 2 ans en 1h et 4h.
- **Binance** : seulement les paires spot, via les points d'accès publics de données de marché.
- « TradingView » est une marque déposée : il faudra renommer l'app si elle est un jour distribuée.

## Prochaines étapes possibles

1. Outils de dessin (lignes de tendance, niveaux horizontaux, Fibonacci), sauvegardés par symbole
2. Alertes de prix avec notifications
3. Synchronisation iCloud de la watchlist et des indicateurs entre le Mac et l'iPhone
4. Échelle logarithmique ou en %, déplacement vertical, comparaison de symboles
5. Plusieurs graphiques côte à côte (Mac, iPhone Duo déplié)
6. Widgets et Live Activities
7. Source de données pro avec clé API stockée dans le trousseau
